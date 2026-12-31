//! `simurvan defaults` (ADR 0259): the app that opens each kind of thing,
//! chosen once and followed everywhere.
//!
//! Every kind but the terminal is the freedesktop MIME default in
//! `~/.config/mimeapps.list` (every app that opens a file or a link reads
//! it); the terminal is the first entry of `~/.config/xdg-terminals.list`
//! (the freedesktop list of terminals). The keys (SUPER+Return, the Files,
//! browser and editor keys), "open in terminal" in the menu, a project's
//! terminal and the System panel's terminal all start through
//! `simurvan defaults open` / `launch`, which read the same two files, so
//! there is one source of truth and nothing else to keep in step.
//!
//! The candidates are the installed apps whose desktop files say they open
//! that kind (their MIME types, or the `TerminalEmulator` category), read
//! from every applications folder of the XDG data dirs, Flatpak's exports
//! included; nothing is invented. Choosing writes the default for every
//! MIME type of the kind (not just one), keeps every other line of the
//! file, and replaces the file in one rename.

use crate::write_text;
use serde::Serialize;
use std::collections::{BTreeMap, HashMap};
use std::ffi::OsString;
use std::fmt::Write as _;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};

/// One kind of thing an app opens.
#[derive(Debug)]
pub struct Kind {
    pub id: &'static str,
    pub title: &'static str,
    /// The line icon the menu draws for it.
    pub icon: &'static str,
    /// The words the menu's Install search looks for an app of this kind with.
    pub install: &'static str,
    /// Every MIME type of the kind; empty for the terminal.
    pub types: &'static [&'static str],
    /// The types that make the kind: an app is a candidate when it opens
    /// one of them, and choosing it always sets all of them. The rest of
    /// `types` are set only when the app says it opens them.
    pub core: &'static [&'static str],
    /// Desktop categories that rank an app first (and, with
    /// `needs_category`, are required).
    pub categories: &'static [&'static str],
    pub needs_category: bool,
    /// The key in `simurvan.apps` (hypr/apps.lua) this kind's key runs.
    pub key: Option<&'static str>,
}

const EDITOR_TYPES: &[&str] = &[
    "text/plain",
    "text/markdown",
    "text/x-log",
    "text/csv",
    "application/x-shellscript",
    "application/json",
    "application/xml",
    "application/toml",
    "application/yaml",
    "text/x-python",
    "text/x-csrc",
    "text/x-chdr",
    "text/x-c++src",
    "text/x-c++hdr",
    "text/rust",
    "text/x-go",
    "text/x-java",
    "text/javascript",
    "text/css",
    "text/x-makefile",
];

/// Every kind, in the order the menu shows them.
pub const KINDS: &[Kind] = &[
    Kind {
        id: "browser",
        title: "Web browser",
        icon: "globe",
        install: "browser",
        types: &[
            "x-scheme-handler/http",
            "x-scheme-handler/https",
            "text/html",
            "application/xhtml+xml",
            "x-scheme-handler/about",
            "x-scheme-handler/unknown",
        ],
        core: &[
            "x-scheme-handler/http",
            "x-scheme-handler/https",
            "text/html",
        ],
        categories: &["WebBrowser"],
        needs_category: false,
        key: Some("browser"),
    },
    Kind {
        id: "terminal",
        title: "Terminal",
        icon: "terminal",
        install: "terminal",
        types: &[],
        core: &[],
        categories: &["TerminalEmulator"],
        needs_category: true,
        key: Some("terminal"),
    },
    Kind {
        id: "editor",
        title: "Text editor",
        icon: "file-text",
        install: "text editor",
        types: EDITOR_TYPES,
        core: EDITOR_TYPES,
        categories: &["TextEditor"],
        needs_category: true,
        key: Some("editor"),
    },
    Kind {
        id: "files",
        title: "Files",
        icon: "folder",
        install: "file manager",
        types: &["inode/directory"],
        core: &["inode/directory"],
        categories: &["FileManager"],
        needs_category: true,
        key: Some("files"),
    },
    Kind {
        id: "mail",
        title: "Mail",
        icon: "mail",
        install: "mail",
        types: &[
            "x-scheme-handler/mailto",
            "message/rfc822",
            "application/mbox",
        ],
        core: &["x-scheme-handler/mailto"],
        categories: &["Email"],
        needs_category: false,
        key: None,
    },
    Kind {
        id: "documents",
        title: "PDF and documents",
        icon: "book-open",
        install: "pdf viewer",
        types: &[
            "application/pdf",
            "application/epub+zip",
            "image/vnd.djvu",
            "application/postscript",
            "application/oxps",
            "application/vnd.comicbook+zip",
        ],
        core: &["application/pdf"],
        categories: &["Viewer", "Office"],
        needs_category: false,
        key: None,
    },
    Kind {
        id: "images",
        title: "Images",
        icon: "image",
        install: "image viewer",
        types: &[
            "image/png",
            "image/jpeg",
            "image/gif",
            "image/webp",
            "image/svg+xml",
            "image/bmp",
            "image/tiff",
            "image/avif",
            "image/heic",
            "image/jxl",
            "image/x-icon",
        ],
        core: &["image/png", "image/jpeg"],
        categories: &["Viewer", "Graphics"],
        needs_category: false,
        key: None,
    },
    Kind {
        id: "video",
        title: "Video",
        icon: "video",
        install: "video player",
        types: &[
            "video/mp4",
            "video/webm",
            "video/x-matroska",
            "video/quicktime",
            "video/x-msvideo",
            "video/mpeg",
            "video/ogg",
            "video/3gpp",
            "video/x-flv",
        ],
        core: &["video/mp4", "video/webm", "video/x-matroska"],
        categories: &["Video", "Player"],
        needs_category: false,
        key: None,
    },
    Kind {
        id: "music",
        title: "Music",
        icon: "music",
        install: "music player",
        types: &[
            "audio/mpeg",
            "audio/flac",
            "audio/ogg",
            "audio/x-vorbis+ogg",
            "audio/opus",
            "audio/x-opus+ogg",
            "audio/wav",
            "audio/x-wav",
            "audio/mp4",
            "audio/aac",
        ],
        core: &["audio/mpeg", "audio/flac", "audio/ogg"],
        categories: &["Audio", "Player", "Music"],
        needs_category: false,
        key: None,
    },
    Kind {
        id: "archives",
        title: "Archives",
        icon: "archive",
        install: "archive",
        types: &[
            "application/zip",
            "application/x-tar",
            "application/x-compressed-tar",
            "application/x-xz-compressed-tar",
            "application/x-zstd-compressed-tar",
            "application/x-bzip2-compressed-tar",
            "application/x-7z-compressed",
            "application/vnd.rar",
            "application/x-rar",
            "application/gzip",
            "application/x-xz",
            "application/zstd",
        ],
        core: &[
            "application/zip",
            "application/x-tar",
            "application/x-compressed-tar",
        ],
        categories: &["Archiving", "Compression"],
        needs_category: false,
        key: None,
    },
];

/// Simurvan's own terminal (hypr/apps.lua before ADR 0259): what opens
/// when no terminal is chosen anywhere and it is installed.
pub const BASE_TERMINAL: &str = "foot.desktop";

/// The kind called `id`.
pub fn kind(id: &str) -> Option<&'static Kind> {
    KINDS.iter().find(|k| k.id == id)
}

/// Where the XDG files are, read once from the environment (or a stand-in
/// tree in the tests).
#[derive(Debug, Clone)]
pub struct Env {
    pub config_home: PathBuf,
    pub config_dirs: Vec<PathBuf>,
    pub data_home: PathBuf,
    pub data_dirs: Vec<PathBuf>,
    /// `XDG_CURRENT_DESKTOP`, lowercased, for `<desktop>-mimeapps.list`.
    pub desktops: Vec<String>,
    /// `PATH`, for a desktop file's `TryExec`.
    pub path: Vec<PathBuf>,
    /// Flatpak's system-wide exports (`/var/lib/flatpak/exports/share`).
    pub flatpak_system: PathBuf,
}

/// The absolute paths of a `:`-list; the XDG spec ignores relative ones.
fn abs_list(v: Option<OsString>, fallback: &str) -> Vec<PathBuf> {
    let v = v.filter(|s| !s.is_empty());
    let text = v.map_or_else(|| fallback.to_owned(), |s| s.to_string_lossy().into_owned());
    text.split(':')
        .filter(|p| p.starts_with('/'))
        .map(PathBuf::from)
        .collect()
}

fn abs_dir(v: Option<OsString>, fallback: PathBuf) -> PathBuf {
    v.map(PathBuf::from)
        .filter(|p| p.is_absolute())
        .unwrap_or(fallback)
}

impl Env {
    /// This session's.
    pub fn from_process() -> Self {
        let var = std::env::var_os;
        let home = var("HOME").map_or_else(|| PathBuf::from("/"), PathBuf::from);
        Self {
            config_home: abs_dir(var("XDG_CONFIG_HOME"), home.join(".config")),
            config_dirs: abs_list(var("XDG_CONFIG_DIRS"), "/etc/xdg"),
            data_home: abs_dir(var("XDG_DATA_HOME"), home.join(".local/share")),
            data_dirs: abs_list(var("XDG_DATA_DIRS"), "/usr/local/share:/usr/share"),
            desktops: var("XDG_CURRENT_DESKTOP")
                .map(|d| {
                    d.to_string_lossy()
                        .split(':')
                        .filter(|s| !s.is_empty())
                        .map(str::to_lowercase)
                        .collect()
                })
                .unwrap_or_default(),
            path: abs_list(var("PATH"), "/usr/local/bin:/usr/bin"),
            flatpak_system: PathBuf::from("/var/lib/flatpak/exports/share"),
        }
    }

    /// The data dirs apps are read from, most important first: the
    /// person's own, Flatpak's exports (the person's, then the system's,
    /// as Flatpak's own login script puts them, when the session's
    /// `XDG_DATA_DIRS` does not list them already), then `XDG_DATA_DIRS`.
    pub fn data_search(&self) -> Vec<PathBuf> {
        let mut out = vec![self.data_home.clone()];
        let listed = |p: &Path| self.data_dirs.iter().any(|d| same_dir(d, p));
        for f in [
            self.data_home.join("flatpak/exports/share"),
            self.flatpak_system.clone(),
        ] {
            if !listed(&f) {
                out.push(f);
            }
        }
        for d in &self.data_dirs {
            if !out.iter().any(|o| same_dir(o, d)) {
                out.push(d.clone());
            }
        }
        out
    }

    /// The mimeapps.list files, most important first (XDG MIME
    /// applications spec), each with whether it is the person's own.
    pub fn mimeapps_files(&self) -> Vec<(PathBuf, bool)> {
        let mut out = Vec::new();
        let mut add = |dir: &Path, user: bool| {
            for d in &self.desktops {
                out.push((dir.join(format!("{d}-mimeapps.list")), user));
            }
            out.push((dir.join("mimeapps.list"), user));
        };
        add(&self.config_home, true);
        for d in &self.config_dirs {
            add(d, false);
        }
        add(&self.data_home.join("applications"), true);
        for d in &self.data_dirs {
            add(&d.join("applications"), false);
        }
        out
    }

    /// The xdg-terminals.list files, most important first.
    pub fn terminal_files(&self) -> Vec<(PathBuf, bool)> {
        let mut out = Vec::new();
        let mut add = |dir: &Path, user: bool| {
            for d in &self.desktops {
                out.push((dir.join(format!("{d}-xdg-terminals.list")), user));
            }
            out.push((dir.join("xdg-terminals.list"), user));
        };
        add(&self.config_home, true);
        for d in &self.config_dirs {
            add(d, false);
        }
        out
    }

    fn on_path(&self, program: &str) -> bool {
        if program.contains('/') {
            return is_executable(Path::new(program));
        }
        self.path.iter().any(|d| is_executable(&d.join(program)))
    }
}

fn same_dir(a: &Path, b: &Path) -> bool {
    a.components().eq(b.components())
}

fn is_executable(p: &Path) -> bool {
    std::fs::metadata(p).is_ok_and(|m| m.is_file() && m.permissions().mode() & 0o111 != 0)
}

/// An installed app, from its desktop file.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Entry {
    /// The desktop file ID (`org.example.App.desktop`).
    pub id: String,
    pub name: String,
    pub icon: String,
    pub exec: String,
    /// `Path=`: the folder it starts in.
    pub work_dir: String,
    pub terminal: bool,
    pub mime: Vec<String>,
    pub categories: Vec<String>,
    pub file: PathBuf,
    /// The freedesktop terminal keys: how this terminal takes a command,
    /// a folder and a title (`X-TerminalArgExec` and so on), when given.
    pub arg_exec: Option<String>,
    pub arg_dir: Option<String>,
    pub arg_title: Option<String>,
}

/// A desktop file value with its escapes (`\s`, `\n`, `\t`, `\r`, `\\`)
/// read.
pub(crate) fn unescape(v: &str) -> String {
    let mut out = String::with_capacity(v.len());
    let mut it = v.chars();
    while let Some(c) = it.next() {
        if c != '\\' {
            out.push(c);
            continue;
        }
        match it.next() {
            Some('s') => out.push(' '),
            Some('n') => out.push('\n'),
            Some('t') => out.push('\t'),
            Some('r') => out.push('\r'),
            // `\\`, or a backslash that ends the value: one backslash.
            Some('\\') | None => out.push('\\'),
            Some(o) => {
                out.push('\\');
                out.push(o);
            }
        }
    }
    out
}

fn list(v: &str) -> Vec<String> {
    v.split(';')
        .map(str::trim)
        .filter(|s| !s.is_empty())
        .map(str::to_owned)
        .collect()
}

/// What a desktop file says, when it is an app that can be started
/// (`Type=Application`, a name and a command, not `Hidden`). `TryExec` is
/// checked by [`scan`].
pub fn parse_entry(text: &str) -> Option<(Entry, Option<String>)> {
    let mut e = Entry::default();
    let mut in_main = false;
    let mut kind = String::new();
    let mut hidden = false;
    let mut try_exec = None;
    for line in text.lines() {
        let line = line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if line.starts_with('[') {
            in_main = line == "[Desktop Entry]";
            continue;
        }
        if !in_main {
            continue;
        }
        let Some((k, v)) = line.split_once('=') else {
            continue;
        };
        let (k, v) = (k.trim(), unescape(v.trim()));
        match k {
            "Type" => kind = v,
            "Name" => e.name = v,
            "Icon" => e.icon = v,
            "Exec" => e.exec = v,
            "Path" => e.work_dir = v,
            "TryExec" => try_exec = Some(v),
            "Terminal" => e.terminal = v == "true",
            "Hidden" => hidden = v == "true",
            "MimeType" => e.mime = list(&v),
            "Categories" => e.categories = list(&v),
            "X-TerminalArgExec" => e.arg_exec = Some(v),
            "X-TerminalArgDir" => e.arg_dir = Some(v),
            "X-TerminalArgTitle" => e.arg_title = Some(v),
            _ => {}
        }
    }
    (kind == "Application" && !hidden && !e.name.is_empty() && !e.exec.is_empty())
        .then_some((e, try_exec))
}

/// Every app installed, by desktop file ID. A file in a more important
/// folder hides one with the same ID further down, a Hidden one too.
pub fn scan(env: &Env) -> BTreeMap<String, Entry> {
    let mut seen: HashMap<String, Option<Entry>> = HashMap::new();
    for dir in env.data_search() {
        let apps = dir.join("applications");
        let mut found = Vec::new();
        walk(&apps, "", 0, &mut found);
        for (id, file) in found {
            if seen.contains_key(&id) {
                continue;
            }
            let entry = std::fs::read_to_string(&file)
                .ok()
                .and_then(|t| parse_entry(&t))
                .filter(|(_, try_exec)| try_exec.as_deref().is_none_or(|p| env.on_path(p)))
                .map(|(mut e, _)| {
                    e.id.clone_from(&id);
                    e.file = file;
                    e
                });
            seen.insert(id, entry);
        }
    }
    seen.into_iter()
        .filter_map(|(id, e)| e.map(|e| (id, e)))
        .collect()
}

/// Desktop files under `dir`, with their IDs (a subfolder's name joined
/// with `-`), at most a few folders deep.
fn walk(dir: &Path, prefix: &str, depth: usize, out: &mut Vec<(String, PathBuf)>) {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return;
    };
    let mut items: Vec<_> = rd.flatten().collect();
    items.sort_by_key(std::fs::DirEntry::file_name);
    for it in items {
        let name = it.file_name().to_string_lossy().into_owned();
        let path = it.path();
        if path.is_dir() {
            if depth < 3 {
                walk(&path, &format!("{prefix}{name}-"), depth + 1, out);
            }
        } else if name.ends_with(".desktop") {
            out.push((format!("{prefix}{name}"), path));
        }
    }
}

/// A desktop file ID as given: `firefox` or `firefox.desktop`.
pub fn desktop_id(id: &str) -> String {
    if id.ends_with(".desktop") {
        id.to_owned()
    } else {
        format!("{id}.desktop")
    }
}

/// The installed apps that open `kind`, best first: those of the kind's
/// categories, then by name.
pub fn candidates<'a>(kind: &Kind, apps: &'a BTreeMap<String, Entry>) -> Vec<&'a Entry> {
    let mut out: Vec<&Entry> = apps.values().filter(|e| is_candidate(kind, e)).collect();
    out.sort_by_key(|e| (!in_categories(kind, e), e.name.to_lowercase(), e.id.clone()));
    out
}

fn in_categories(kind: &Kind, e: &Entry) -> bool {
    e.categories
        .iter()
        .any(|c| kind.categories.contains(&c.as_str()))
}

fn is_candidate(kind: &Kind, e: &Entry) -> bool {
    let cat = in_categories(kind, e);
    if kind.core.is_empty() {
        // A terminal's server or daemon (`foot --server`) opens no window
        // and takes no command: not a terminal to choose.
        let server = exec_words(&e.exec)
            .iter()
            .any(|w| w == "--server" || w == "--daemon");
        return cat && !server;
    }
    let opens = e.mime.iter().any(|m| kind.core.contains(&m.as_str()));
    opens && (cat || !kind.needs_category)
}

/// A mimeapps.list or xdg-terminals.list, as lines kept exactly.
#[derive(Debug, Default)]
struct Ini {
    lines: Vec<String>,
}

impl Ini {
    /// The file's lines; a missing file is an empty one. A file that is
    /// there but cannot be read is an error, so it is never written over.
    fn load(path: &Path) -> std::io::Result<Self> {
        match std::fs::read_to_string(path) {
            Ok(t) => Ok(Self {
                lines: t.lines().map(str::to_owned).collect(),
            }),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(Self::default()),
            Err(e) => Err(e),
        }
    }

    /// For finding what opens what: a list that cannot be read names
    /// nothing.
    fn read(path: &Path) -> Self {
        Self::load(path).unwrap_or_default()
    }

    /// For a choice: the list to change, refused when it cannot be read.
    fn load_to_change(path: &Path) -> Result<Self, Refused> {
        Self::load(path).map_err(|e| Refused::Unreadable {
            path: path.to_path_buf(),
            error: e.to_string(),
        })
    }

    /// The IDs a section gives `mime`, in order.
    fn get(&self, section: &str, mime: &str) -> Vec<String> {
        let mut inside = false;
        for l in &self.lines {
            let t = l.trim();
            if t.starts_with('[') {
                inside = t == format!("[{section}]");
                continue;
            }
            if !inside {
                continue;
            }
            if let Some((k, v)) = t.split_once('=')
                && k.trim() == mime
            {
                return list(v);
            }
        }
        Vec::new()
    }

    /// Sets `mime` to `value` in `section` (made at the end when missing),
    /// in place of its line, a second line for it dropped; every other
    /// line as it was.
    fn set(&mut self, section: &str, mime: &str, value: Option<&str>) {
        let head = format!("[{section}]");
        let mut start = None;
        let mut end = self.lines.len();
        for (i, l) in self.lines.iter().enumerate() {
            let t = l.trim();
            if t.starts_with('[') {
                if start.is_some() {
                    end = i;
                    break;
                }
                if t == head {
                    start = Some(i);
                }
            }
        }
        let Some(start) = start else {
            let Some(value) = value else { return };
            if self.lines.last().is_some_and(|l| !l.trim().is_empty()) {
                self.lines.push(String::new());
            }
            self.lines.push(head);
            self.lines.push(format!("{mime}={value}"));
            return;
        };
        let mut done = false;
        let mut i = start + 1;
        while i < end {
            let is_it = self.lines[i]
                .trim()
                .split_once('=')
                .is_some_and(|(k, _)| k.trim() == mime);
            if is_it && !done && value.is_some() {
                self.lines[i] = format!("{mime}={}", value.unwrap_or_default());
                done = true;
            } else if is_it {
                self.lines.remove(i);
                end -= 1;
                continue;
            }
            i += 1;
        }
        if !done && let Some(value) = value {
            // After the section's last line that says something.
            let mut at = end;
            while at > start + 1 && self.lines[at - 1].trim().is_empty() {
                at -= 1;
            }
            self.lines.insert(at, format!("{mime}={value}"));
        }
    }

    fn text(&self) -> String {
        let mut t = self.lines.join("\n");
        t.push('\n');
        t
    }
}

/// Where a default came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum From {
    /// One of the person's own files.
    User,
    /// A file of the system (or Simurvan's own terminal).
    System,
    /// Nothing chose one: the first app that opens it.
    None,
}

/// The app that opens `mime` now, as the MIME applications spec finds it:
/// the first installed app a mimeapps.list names as its default, most
/// important file first; else the first installed app that says it opens
/// it (added associations first), leaving out removed ones. Also the first
/// app named that is not installed (a browser that comes later).
fn effective<'a>(
    files: &[(PathBuf, bool, Ini)],
    apps: &'a BTreeMap<String, Entry>,
    kind: &Kind,
    mime: &str,
) -> (Option<&'a Entry>, From, String) {
    let mut missing = String::new();
    for (_, user, ini) in files {
        for id in ini.get("Default Applications", mime) {
            if let Some(e) = apps.get(&id) {
                return (
                    Some(e),
                    if *user { From::User } else { From::System },
                    missing,
                );
            }
            if missing.is_empty() {
                missing = id;
            }
        }
    }
    if let Some(e) = added(files, apps, mime) {
        return (Some(e), From::None, missing);
    }
    // The desktop files are below every list: every removal applies.
    let removed: Vec<String> = files
        .iter()
        .flat_map(|(_, _, ini)| ini.get("Removed Associations", mime))
        .collect();
    let mut openers: Vec<&Entry> = apps
        .values()
        .filter(|e| e.mime.iter().any(|m| m == mime) && !removed.contains(&e.id))
        .collect();
    openers.sort_by_key(|e| (!in_categories(kind, e), e.name.to_lowercase(), e.id.clone()));
    (openers.first().copied(), From::None, missing)
}

/// The first installed app an added association gives `mime`, most
/// important file first. A file's removals apply to itself and the files
/// below it, never to one above it (the MIME applications spec), so a
/// system's removal cannot undo the person's own addition.
fn added<'a>(
    files: &[(PathBuf, bool, Ini)],
    apps: &'a BTreeMap<String, Entry>,
    mime: &str,
) -> Option<&'a Entry> {
    let mut removed: Vec<String> = Vec::new();
    for (_, _, ini) in files {
        removed.extend(ini.get("Removed Associations", mime));
        let found = ini
            .get("Added Associations", mime)
            .into_iter()
            .filter(|id| !removed.contains(id))
            .find_map(|id| apps.get(&id));
        if found.is_some() {
            return found;
        }
    }
    None
}

/// The terminal now: the first installed terminal an xdg-terminals.list
/// names, most important file first; else Simurvan's own terminal; else
/// the first one installed.
fn effective_terminal<'a>(
    env: &Env,
    apps: &'a BTreeMap<String, Entry>,
) -> (Option<&'a Entry>, From, String) {
    let kind = kind("terminal").unwrap_or(&KINDS[1]);
    let mut missing = String::new();
    // A terminal a list leaves out is never used by a line after it, a
    // list below it or the fallbacks.
    let mut skipped: Vec<String> = Vec::new();
    for (file, user) in env.terminal_files() {
        for line in terminal_lines(&Ini::read(&file)) {
            let id = match line {
                TermLine::Skip(id) => {
                    skipped.push(id);
                    continue;
                }
                TermLine::Use(id) if skipped.contains(&id) => continue,
                TermLine::Use(id) => id,
            };
            match apps.get(&id) {
                Some(e) if in_categories(kind, e) => {
                    return (
                        Some(e),
                        if user { From::User } else { From::System },
                        missing,
                    );
                }
                _ if missing.is_empty() => missing = id,
                _ => {}
            }
        }
    }
    let usable = |e: &&Entry| !skipped.contains(&e.id);
    if let Some(e) = apps.get(BASE_TERMINAL).filter(usable) {
        return (Some(e), From::System, missing);
    }
    (
        candidates(kind, apps).into_iter().find(usable),
        From::None,
        missing,
    )
}

/// One line of an xdg-terminals.list: a terminal to use, or (a leading
/// `-`) one not to.
#[derive(Debug, PartialEq, Eq)]
enum TermLine {
    Use(String),
    Skip(String),
}

/// The lines of a list that name a terminal, in order: one desktop file
/// ID a line, an action after `:` and a leading `+` dropped; comments and
/// blank lines left out.
fn terminal_lines(ini: &Ini) -> Vec<TermLine> {
    ini.lines
        .iter()
        .map(|l| l.trim())
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .map(|l| {
            let (skip, rest) = match l.strip_prefix('-') {
                Some(rest) => (true, rest),
                None => (false, l.trim_start_matches('+')),
            };
            let id = rest.split(':').next().unwrap_or(rest).to_owned();
            if skip {
                TermLine::Skip(id)
            } else {
                TermLine::Use(id)
            }
        })
        .collect()
}

/// An app as the room shows it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct App {
    pub id: String,
    pub name: String,
    pub icon: String,
}

impl App {
    fn of(e: &Entry) -> Self {
        Self {
            id: e.id.clone(),
            name: e.name.clone(),
            icon: e.icon.clone(),
        }
    }
}

/// One kind, its default and its candidates.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Row {
    pub kind: String,
    pub title: String,
    pub icon: String,
    /// The words for the menu's Install search.
    pub install: String,
    /// The app that opens it now; none when no installed app does.
    pub default: Option<App>,
    pub from: From,
    /// The app chosen for it that is not installed (any more, or yet).
    pub missing: String,
    /// Not every type of the kind opens in the default.
    pub mixed: bool,
    /// The person's apps.lua names this kind's key's app itself, so the
    /// key runs that, whatever is chosen here.
    pub keys_override: bool,
    pub candidates: Vec<App>,
}

/// Every kind, as `simurvan defaults list` gives them.
pub fn rows(env: &Env) -> Vec<Row> {
    let apps = scan(env);
    let files = mime_files(env);
    let lua =
        std::fs::read_to_string(env.config_home.join("simurvan/apps.lua")).unwrap_or_default();
    KINDS
        .iter()
        .map(|k| row(env, &files, &apps, k, &lua))
        .collect()
}

fn mime_files(env: &Env) -> Vec<(PathBuf, bool, Ini)> {
    env.mimeapps_files()
        .into_iter()
        .map(|(p, u)| {
            let ini = Ini::read(&p);
            (p, u, ini)
        })
        .collect()
}

fn row(
    env: &Env,
    files: &[(PathBuf, bool, Ini)],
    apps: &BTreeMap<String, Entry>,
    k: &Kind,
    lua: &str,
) -> Row {
    let (default, from, missing, mixed) = if k.core.is_empty() {
        let (d, f, m) = effective_terminal(env, apps);
        (d, f, m, false)
    } else {
        let (d, f, m) = effective(files, apps, k, k.core[0]);
        let mixed = k.core[1..].iter().any(|t| {
            let other = effective(files, apps, k, t).0;
            other.map(|e| &e.id) != d.map(|e| &e.id)
        });
        (d, f, m, mixed)
    };
    let cands = candidates(k, apps);
    Row {
        kind: k.id.to_owned(),
        title: k.title.to_owned(),
        icon: k.icon.to_owned(),
        install: k.install.to_owned(),
        default: default.map(App::of),
        from,
        missing,
        mixed,
        keys_override: k.key.is_some_and(|key| names_key(lua, key)),
        candidates: cands.into_iter().map(App::of).collect(),
    }
}

/// apps.lua sets `simurvan.apps.<key>` on a line that is not a comment.
pub fn names_key(lua: &str, key: &str) -> bool {
    let want = format!("simurvan.apps.{key}");
    lua.lines().any(|l| {
        let l = l.trim();
        if l.starts_with("--") {
            return false;
        }
        l.find(&want).is_some_and(|at| {
            let rest = &l[at + want.len()..];
            let rest = rest.trim_start();
            rest.starts_with('=') && !rest.starts_with("==")
        })
    })
}

/// Why a choice was refused.
#[derive(Debug, PartialEq, Eq)]
pub enum Refused {
    NoKind(String),
    NotOne {
        kind: &'static str,
        id: String,
        choices: Vec<String>,
    },
    /// A list that is there but cannot be read: it is never replaced.
    Unreadable {
        path: PathBuf,
        error: String,
    },
}

impl std::fmt::Display for Refused {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NoKind(k) => write!(
                f,
                "no kind {k}: one of {}",
                KINDS.iter().map(|k| k.id).collect::<Vec<_>>().join(", ")
            ),
            Self::NotOne { kind, id, choices } if choices.is_empty() => {
                write!(
                    f,
                    "{id} is not an installed app for {kind}; none is installed"
                )
            }
            Self::NotOne { kind, id, choices } => write!(
                f,
                "{id} is not an installed app for {kind}; the choices are {}",
                choices.join(", ")
            ),
            Self::Unreadable { path, error } => write!(
                f,
                "could not read {}: {error}; nothing was changed",
                path.display()
            ),
        }
    }
}

/// What `set` would write: each file and its new text.
pub fn plan_set(env: &Env, kind_id: &str, id: &str) -> Result<Vec<(PathBuf, String)>, Refused> {
    let k = kind(kind_id).ok_or_else(|| Refused::NoKind(kind_id.to_owned()))?;
    let apps = scan(env);
    let id = desktop_id(id);
    let cands = candidates(k, &apps);
    let Some(entry) = cands.iter().find(|e| e.id == id) else {
        return Err(Refused::NotOne {
            kind: k.id,
            id,
            choices: cands.iter().map(|e| e.id.clone()).collect(),
        });
    };
    if k.core.is_empty() {
        return plan_terminal(env, &entry.id);
    }
    let types: Vec<&str> = k
        .types
        .iter()
        .copied()
        .filter(|t| k.core.contains(t) || entry.mime.iter().any(|m| m == t))
        .collect();
    let mut out = Vec::new();
    // A desktop's own list of the person's wins over theirs: a type set
    // there is set there too, or the choice would not take.
    for d in &env.desktops {
        let p = env.config_home.join(format!("{d}-mimeapps.list"));
        let mut ini = Ini::load_to_change(&p)?;
        let mut touched = false;
        for t in &types {
            if !ini.get("Default Applications", t).is_empty() {
                ini.set("Default Applications", t, Some(&entry.id));
                touched = true;
            }
        }
        if touched {
            out.push((p, ini.text()));
        }
    }
    let p = env.config_home.join("mimeapps.list");
    let mut ini = Ini::load_to_change(&p)?;
    for t in &types {
        ini.set("Default Applications", t, Some(&entry.id));
        let removed = ini.get("Removed Associations", t);
        if removed.contains(&entry.id) {
            let rest: Vec<String> = removed.into_iter().filter(|r| *r != entry.id).collect();
            let v = rest.iter().fold(String::new(), |mut v, r| {
                v.push_str(r);
                v.push(';');
                v
            });
            ini.set(
                "Removed Associations",
                t,
                (!rest.is_empty()).then_some(v.as_str()),
            );
        }
    }
    out.push((p, ini.text()));
    Ok(out)
}

/// The terminal first in the person's list (and in a desktop's own list of
/// theirs that names terminals), the rest kept as they were.
fn plan_terminal(env: &Env, id: &str) -> Result<Vec<(PathBuf, String)>, Refused> {
    let mut lists = Vec::new();
    for d in &env.desktops {
        let p = env.config_home.join(format!("{d}-xdg-terminals.list"));
        let ini = Ini::load_to_change(&p)?;
        if !terminal_lines(&ini).is_empty() {
            lists.push((p, ini));
        }
    }
    let p = env.config_home.join("xdg-terminals.list");
    let ini = Ini::load_to_change(&p)?;
    lists.push((p, ini));
    Ok(lists
        .into_iter()
        .map(|(p, ini)| (p, terminal_first(&ini, id)))
        .collect())
}

/// `ini` with `id` its first terminal: after the leading comments, every
/// other line naming it (to use or not) taken out.
fn terminal_first(ini: &Ini, id: &str) -> String {
    let named = |l: &str| {
        let l = l.trim().trim_start_matches(['+', '-']);
        l.split(':').next().unwrap_or(l) == id
    };
    let lead = ini
        .lines
        .iter()
        .take_while(|l| l.trim().starts_with('#'))
        .count();
    let mut lines: Vec<String> = ini.lines[..lead].to_vec();
    lines.push(id.to_owned());
    lines.extend(ini.lines[lead..].iter().filter(|l| !named(l)).cloned());
    Ini { lines }.text()
}

/// The words of an Exec line, its quoting read (XDG desktop entry spec):
/// a double-quoted word keeps its spaces, and `\"`, `` \` ``, `\$` and
/// `\\` inside it are those characters.
pub fn exec_words(exec: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut has = false;
    let mut quoted = false;
    let mut it = exec.chars();
    while let Some(c) = it.next() {
        match c {
            '"' => {
                quoted = !quoted;
                has = true;
            }
            '\\' => {
                if let Some(n) = it.next() {
                    cur.push(n);
                    has = true;
                }
            }
            c if c.is_whitespace() && !quoted => {
                if has {
                    out.push(std::mem::take(&mut cur));
                    has = false;
                }
            }
            c => {
                cur.push(c);
                has = true;
            }
        }
    }
    if has {
        out.push(cur);
    }
    out
}

/// The command that starts `e` with `args` (files or links): its Exec with
/// the field codes filled in (`%f`/`%u` the first, `%F`/`%U` all, `%i`
/// its icon, `%c` its name, `%k` its file) and the old ones taken out. An
/// app with no file code is not given them, as the spec says.
pub fn app_argv(e: &Entry, args: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for w in exec_words(&e.exec) {
        match w.as_str() {
            "%F" | "%U" => out.extend(args.iter().cloned()),
            "%f" | "%u" => out.extend(args.first().cloned()),
            "%i" => {
                if !e.icon.is_empty() {
                    out.push("--icon".into());
                    out.push(e.icon.clone());
                }
            }
            _ => {
                let mut s = String::new();
                let mut it = w.chars();
                while let Some(c) = it.next() {
                    if c != '%' {
                        s.push(c);
                        continue;
                    }
                    match it.next() {
                        Some('%') => s.push('%'),
                        Some('f' | 'u') => s.push_str(args.first().map_or("", String::as_str)),
                        Some('c') => s.push_str(&e.name),
                        Some('k') => s.push_str(&e.file.to_string_lossy()),
                        _ => {}
                    }
                }
                if !s.is_empty() {
                    out.push(s);
                }
            }
        }
    }
    out
}

/// How a terminal takes a command, a folder and a title: its own
/// X-TerminalArg* keys when its desktop file has them, else what the
/// common terminals take, else `-e` and the folder it is started in.
fn terminal_flags(t: &Entry) -> (String, Option<String>, Option<String>) {
    let program = exec_words(&t.exec)
        .first()
        .map(|p| p.rsplit('/').next().unwrap_or(p).to_owned())
        .unwrap_or_default();
    let (exec, dir, title) = match program.as_str() {
        "foot" | "footclient" => ("--", Some("--working-directory="), Some("--title")),
        "kitty" => ("", Some("--directory="), Some("--title=")),
        "alacritty" | "ghostty" => ("-e", Some("--working-directory="), Some("--title=")),
        "wezterm" => ("--", None, None),
        "xterm" | "uxterm" => ("-e", None, Some("-T")),
        _ => ("-e", None, None),
    };
    (
        t.arg_exec.clone().unwrap_or_else(|| exec.to_owned()),
        t.arg_dir
            .clone()
            .or_else(|| dir.map(str::to_owned))
            .filter(|s| !s.is_empty()),
        t.arg_title
            .clone()
            .or_else(|| title.map(str::to_owned))
            .filter(|s| !s.is_empty()),
    )
}

/// `--flag=` joined to its value, `--flag` and its value as two words.
fn flag(out: &mut Vec<String>, f: &str, v: &str) {
    if f.ends_with('=') {
        out.push(format!("{f}{v}"));
    } else {
        out.push(f.to_owned());
        out.push(v.to_owned());
    }
}

/// The command that opens terminal `t` in `dir` (also started there, for
/// a terminal that takes no folder), titled `title`, running `cmd`.
pub fn terminal_argv(
    t: &Entry,
    dir: Option<&Path>,
    title: Option<&str>,
    cmd: &[String],
) -> Vec<String> {
    let mut out = app_argv(t, &[]);
    let (exec, dir_flag, title_flag) = terminal_flags(t);
    if let (Some(f), Some(v)) = (title_flag, title) {
        flag(&mut out, &f, v);
    }
    if let (Some(f), Some(d)) = (dir_flag, dir) {
        flag(&mut out, &f, &d.to_string_lossy());
    }
    if !cmd.is_empty() {
        out.extend(exec.split_whitespace().map(str::to_owned));
        out.extend(cmd.iter().cloned());
    }
    out
}

/// What to start: the command and the folder to start it in.
#[derive(Debug, PartialEq, Eq)]
pub struct Start {
    pub argv: Vec<String>,
    pub dir: Option<PathBuf>,
}

/// Why nothing can be started.
#[derive(Debug, PartialEq, Eq)]
pub enum Nothing {
    NoKind(String),
    NoApp(String),
    /// None installed for the kind: its title and the app chosen but not
    /// there.
    NoneFor {
        title: &'static str,
        missing: String,
    },
}

impl Nothing {
    /// The title and the words of the note that says so.
    pub fn words(&self) -> (String, String) {
        match self {
            Self::NoKind(k) => (format!("No kind {k}"), String::new()),
            Self::NoApp(id) => (
                format!("Cannot open {id}"),
                "It is not installed.".to_owned(),
            ),
            Self::NoneFor { missing, .. } if missing == "chromium.desktop" => (
                "Chromium is not installed yet".to_owned(),
                "It installs on its own when this computer is online. Or choose another in Default apps.".to_owned(),
            ),
            Self::NoneFor { title, .. } => (
                format!("No app for {}", title.to_lowercase()),
                "Choose one in Default apps (the menu's Settings), or install one from Install."
                    .to_owned(),
            ),
        }
    }
}

/// The app that runs in a terminal goes in the default terminal.
fn in_terminal(
    env: &Env,
    apps: &BTreeMap<String, Entry>,
    e: &Entry,
    argv: Vec<String>,
) -> Result<Vec<String>, Nothing> {
    if !e.terminal {
        return Ok(argv);
    }
    let (t, _, missing) = effective_terminal(env, apps);
    let t = t.ok_or(Nothing::NoneFor {
        title: "Terminal",
        missing,
    })?;
    Ok(terminal_argv(t, None, Some(&e.name), &argv))
}

fn work_dir(e: &Entry, dir: Option<&Path>) -> Option<PathBuf> {
    dir.map(Path::to_path_buf)
        .or_else(|| (!e.work_dir.is_empty()).then(|| PathBuf::from(&e.work_dir)))
}

/// `simurvan defaults open KIND`: what starts the default app of the kind
/// with `args` (the terminal: `dir`, `title` and a command).
pub fn plan_open(
    env: &Env,
    kind_id: &str,
    dir: Option<&Path>,
    title: Option<&str>,
    args: &[String],
) -> Result<Start, Nothing> {
    let k = kind(kind_id).ok_or_else(|| Nothing::NoKind(kind_id.to_owned()))?;
    let apps = scan(env);
    if k.core.is_empty() {
        let (t, _, missing) = effective_terminal(env, &apps);
        let t = t.ok_or(Nothing::NoneFor {
            title: k.title,
            missing,
        })?;
        return Ok(Start {
            argv: terminal_argv(t, dir, title, args),
            dir: work_dir(t, dir),
        });
    }
    let files = mime_files(env);
    let (e, _, missing) = effective(&files, &apps, k, k.core[0]);
    let e = e.ok_or(Nothing::NoneFor {
        title: k.title,
        missing,
    })?;
    let command = in_terminal(env, &apps, e, app_argv(e, args))?;
    Ok(Start {
        argv: command,
        dir: work_dir(e, dir),
    })
}

/// `simurvan defaults launch ID`: what starts the app `id` with `args`, in
/// the default terminal when it runs in one.
pub fn plan_launch(env: &Env, id: &str, args: &[String]) -> Result<Start, Nothing> {
    let apps = scan(env);
    let id = desktop_id(id);
    let e = apps.get(&id).ok_or(Nothing::NoApp(id.clone()))?;
    let command = in_terminal(env, &apps, e, app_argv(e, args))?;
    Ok(Start {
        argv: command,
        dir: work_dir(e, None),
    })
}

/// Whether an app started now goes into a scope of its own under this
/// person's `app.slice` (ADR 0393): their service manager answers (its
/// socket in `runtime`), `systemd-run` is on `path`, and this process is
/// not in `app.slice` already (`cgroup`, `/proc/self/cgroup`: a key that
/// started `simurvan defaults open` through `open-app` scoped it once).
pub fn wants_app_scope(runtime: Option<&Path>, path: &[PathBuf], cgroup: &str) -> bool {
    runtime.is_some_and(|r| r.join("systemd/private").exists())
        && path.iter().any(|d| d.join("systemd-run").is_file())
        && !cgroup.lines().any(|l| l.contains("/app.slice/"))
}

/// `argv` run in a scope of its own under `app.slice` (ADR 0393): when
/// memory runs short, systemd-oomd stops an app there, never the desktop
/// (Hyprland and the shell stay in the login session's scope). The scope
/// is named for the program and this process (`systemd-run --scope` runs
/// it in this process), from the characters a unit name takes.
pub fn in_app_scope(argv: Vec<String>, pid: u32) -> Vec<String> {
    let Some(first) = argv.first() else {
        return argv;
    };
    let base = Path::new(first)
        .file_name()
        .map_or_else(|| first.clone(), |b| b.to_string_lossy().into_owned());
    let name: String = base
        .chars()
        .map(|c| {
            if c.is_ascii_alphanumeric() || "_.:-".contains(c) {
                c
            } else {
                '_'
            }
        })
        .collect();
    let mut out: Vec<String> = [
        "systemd-run",
        "--user",
        "--scope",
        "--slice=app.slice",
        "--collect",
        "--quiet",
    ]
    .iter()
    .map(|s| (*s).to_owned())
    .collect();
    out.push(format!("--unit=app-simurvan-{name}-{pid}"));
    out.push("--".to_owned());
    out.extend(argv);
    out
}

/// The desktop shell's allocator line (ADR 0397), the same as
/// `SHELL_MALLOC_CONF` in `/usr/share/simurvan/bin/client-env` (a test keeps
/// them equal).
pub const SHELL_MALLOC_CONF: &str = "narenas:2,tcache_max:4096,background_thread:true,dirty_decay_ms:1000,muzzy_decay_ms:0,thp:never";

/// The shell's own settings an app it starts must not inherit (ADR 0397):
/// the variables, among those `get` reads, that hold exactly what
/// `client-env --shell` set. A value the person set themselves stays.
pub fn shell_only(get: impl Fn(&str) -> Option<String>) -> Vec<&'static str> {
    [
        ("MALLOC_CONF", SHELL_MALLOC_CONF),
        ("QS_DISABLE_FILE_WATCHER", "1"),
        ("QS_NO_RELOAD_POPUP", "1"),
    ]
    .into_iter()
    .filter(|(k, v)| get(k).as_deref() == Some(*v))
    .map(|(k, _)| k)
    .collect()
}

/// Starts it in place of this process (the keys' and the menu's start
/// costs one process, not two); says why not with a note on the screen.
fn exec(start: Result<Start, Nothing>) -> ExitCode {
    let start = match start {
        Ok(s) => s,
        Err(why) => {
            let (title, body) = why.words();
            crate::tell(&format!("error: {title}. {body}\n"));
            let _ = Command::new("notify-send")
                .args(["-a", "Simurvan", &title, &body])
                .status();
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    let runtime = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from);
    let path: Vec<PathBuf> = std::env::var_os("PATH")
        .map(|p| std::env::split_paths(&p).collect())
        .unwrap_or_default();
    let cgroup = std::fs::read_to_string("/proc/self/cgroup").unwrap_or_default();
    let run = if wants_app_scope(runtime.as_deref(), &path, &cgroup) {
        in_app_scope(start.argv, std::process::id())
    } else {
        start.argv
    };
    let Some((program, args)) = run.split_first() else {
        return ExitCode::from(crate::EXIT_FAILED);
    };
    let mut cmd = Command::new(program);
    cmd.args(args);
    for k in shell_only(|k| std::env::var(k).ok()) {
        cmd.env_remove(k);
    }
    if let Some(d) = start.dir.filter(|d| d.is_dir()) {
        cmd.current_dir(d);
    }
    let e = cmd.exec();
    crate::tell(&format!("error: could not start {program}: {e}\n"));
    ExitCode::from(crate::EXIT_FAILED)
}

/// The kinds no installed app opens, for the health check: the ones a key
/// needs, and the rest.
pub fn unopened(env: &Env) -> (Vec<&'static str>, Vec<&'static str>) {
    let mut keyed = Vec::new();
    let mut rest = Vec::new();
    for (k, r) in KINDS.iter().zip(rows(env)) {
        if r.default.is_none() {
            if k.key.is_some() {
                keyed.push(k.title);
            } else {
                rest.push(k.title);
            }
        }
    }
    (keyed, rest)
}

/// `simurvan defaults list [--json]`.
pub fn list_cmd(json: bool) -> ExitCode {
    let rows = rows(&Env::from_process());
    let text = if json {
        match serde_json::to_string(&rows) {
            Ok(t) => t + "\n",
            Err(e) => {
                crate::tell(&format!("error: {e}\n"));
                return ExitCode::from(crate::EXIT_FAILED);
            }
        }
    } else {
        let mut t = String::new();
        for r in &rows {
            let now = r.default.as_ref().map_or_else(
                || "none installed".to_owned(),
                |a| format!("{} ({})", a.name, a.id),
            );
            let others = r
                .candidates
                .len()
                .saturating_sub(usize::from(r.default.is_some()));
            let _ = write!(t, "{:<10} {now}", r.kind);
            if others > 0 {
                let _ = write!(t, ", {others} more installed");
            }
            t.push('\n');
        }
        t
    };
    crate::emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan defaults set KIND ID`.
pub fn set_cmd(kind_id: &str, id: &str) -> ExitCode {
    let env = Env::from_process();
    let plan = match plan_set(&env, kind_id, id) {
        Ok(p) => p,
        Err(e) => {
            crate::tell(&format!("error: {e}\n"));
            return ExitCode::from(match e {
                Refused::NoKind(_) => crate::EXIT_USAGE,
                Refused::NotOne { .. } => crate::EXIT_FAILED,
                Refused::Unreadable { .. } => crate::EXIT_IO,
            });
        }
    };
    for (path, text) in &plan {
        if let Err(e) = write_text(path, text) {
            crate::tell(&format!("error: could not write {}: {e}\n", path.display()));
            return ExitCode::from(crate::EXIT_IO);
        }
    }
    crate::say(&format!("{kind_id}: {}\n", desktop_id(id)));
    ExitCode::SUCCESS
}

/// `simurvan defaults open KIND`.
pub fn open_cmd(
    kind_id: &str,
    dir: Option<&Path>,
    title: Option<&str>,
    args: &[String],
) -> ExitCode {
    exec(plan_open(&Env::from_process(), kind_id, dir, title, args))
}

/// `simurvan defaults launch ID`.
pub fn launch_cmd(id: &str, args: &[String]) -> ExitCode {
    exec(plan_launch(&Env::from_process(), id, args))
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

    /// ADR 0393: an app the menu or a key starts runs in a scope of its
    /// own under app.slice, where systemd-oomd may stop it; the desktop
    /// stays in the session.
    #[test]
    fn an_app_starts_in_a_scope_of_its_own_under_app_slice() {
        let argv = vec!["/usr/bin/firefox".to_owned(), "--new-window".to_owned()];
        assert_eq!(
            in_app_scope(argv, 4242),
            [
                "systemd-run",
                "--user",
                "--scope",
                "--slice=app.slice",
                "--collect",
                "--quiet",
                "--unit=app-simurvan-firefox-4242",
                "--",
                "/usr/bin/firefox",
                "--new-window",
            ]
        );
        let odd = in_app_scope(vec!["my app+1".to_owned()], 7);
        assert_eq!(odd[6], "--unit=app-simurvan-my_app_1-7");
        assert_eq!(in_app_scope(Vec::new(), 7), Vec::<String>::new());
    }

    /// ADR 0397: an app the shell starts gets none of the shell's own
    /// settings; a value the person set stays.
    #[test]
    fn an_app_never_inherits_the_shells_own_settings() {
        let shell = |k: &str| match k {
            "MALLOC_CONF" => Some(SHELL_MALLOC_CONF.to_owned()),
            "QS_DISABLE_FILE_WATCHER" | "QS_NO_RELOAD_POPUP" => Some("1".to_owned()),
            _ => None,
        };
        assert_eq!(
            shell_only(shell),
            [
                "MALLOC_CONF",
                "QS_DISABLE_FILE_WATCHER",
                "QS_NO_RELOAD_POPUP"
            ]
        );
        let own = |k: &str| (k == "MALLOC_CONF").then(|| "narenas:8".to_owned());
        assert_eq!(shell_only(own), Vec::<&str>::new());
        assert_eq!(shell_only(|_| None), Vec::<&str>::new());
    }

    #[test]
    fn a_scope_only_with_a_service_manager_and_never_twice() {
        let t = tempfile::tempdir().expect("temp dir");
        let run = t.path().join("run");
        let bin = t.path().join("bin");
        std::fs::create_dir_all(run.join("systemd")).expect("run dir");
        std::fs::create_dir_all(&bin).expect("bin dir");
        let path = vec![bin.clone()];
        let session = "0::/user.slice/user-1000.slice/session-2.scope\n";
        // No systemd-run: started as it is.
        std::fs::write(run.join("systemd/private"), "").expect("socket stand-in");
        assert!(!wants_app_scope(Some(&run), &path, session));
        std::fs::write(bin.join("systemd-run"), "").expect("systemd-run stand-in");
        assert!(wants_app_scope(Some(&run), &path, session));
        // No service manager (no socket, or no runtime dir).
        assert!(!wants_app_scope(Some(&bin), &path, session));
        assert!(!wants_app_scope(None, &path, session));
        // Already in app.slice (open-app scoped it): not again.
        let scoped =
            "0::/user.slice/user-1000.slice/user@1000.service/app.slice/app-simurvan-x-1.scope\n";
        assert!(!wants_app_scope(Some(&run), &path, scoped));
    }

    /// A stand-in XDG tree: home, /usr/share, /etc/xdg, Flatpak's exports
    /// and a PATH, all under one folder.
    struct Tree {
        _d: tempfile::TempDir,
        root: PathBuf,
        env: Env,
    }

    impl Tree {
        fn new() -> Self {
            let d = tempfile::tempdir().unwrap();
            let root = d.path().to_path_buf();
            let env = Env {
                config_home: root.join("home/.config"),
                config_dirs: vec![root.join("etc/xdg")],
                data_home: root.join("home/.local/share"),
                data_dirs: vec![root.join("usr/share")],
                desktops: vec!["hyprland".into()],
                path: vec![root.join("bin")],
                flatpak_system: root.join("var/lib/flatpak/exports/share"),
            };
            std::fs::create_dir_all(root.join("bin")).unwrap();
            Self { _d: d, root, env }
        }
        fn put(&self, rel: &str, text: &str) {
            let p = self.root.join(rel);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(p, text).unwrap();
        }
        fn app(&self, dir: &str, id: &str, name: &str, exec: &str, extra: &str) {
            self.put(
                &format!("{dir}/applications/{id}"),
                &format!("[Desktop Entry]\nType=Application\nName={name}\nIcon={}\nExec={exec}\n{extra}\n", id.trim_end_matches(".desktop")),
            );
        }
        fn sys(&self, id: &str, name: &str, exec: &str, extra: &str) {
            self.app("usr/share", id, name, exec, extra);
        }
        fn read(&self, rel: &str) -> String {
            std::fs::read_to_string(self.root.join(rel)).unwrap_or_default()
        }
        fn row(&self, kind: &str) -> Row {
            rows(&self.env)
                .into_iter()
                .find(|r| r.kind == kind)
                .unwrap()
        }
        fn set(&self, kind: &str, id: &str) {
            for (p, t) in plan_set(&self.env, kind, id).unwrap() {
                write_text(&p, &t).unwrap();
            }
        }
    }

    const BROWSER: &str = "MimeType=text/html;x-scheme-handler/http;x-scheme-handler/https;application/xhtml+xml;\nCategories=Network;WebBrowser;";
    const TERM: &str = "Categories=System;TerminalEmulator;";

    fn ids(r: &Row) -> Vec<&str> {
        r.candidates.iter().map(|a| a.id.as_str()).collect()
    }

    #[test]
    fn every_installed_browser_is_a_candidate_and_the_chosen_one_is_the_default() {
        let t = Tree::new();
        t.sys(
            "chromium.desktop",
            "Chromium",
            "/usr/bin/chromium %U",
            BROWSER,
        );
        t.sys(
            "firefox.desktop",
            "Firefox",
            "/usr/lib/firefox/firefox %u",
            BROWSER,
        );
        t.sys(
            "org.gnome.Nautilus.desktop",
            "Files",
            "nautilus --new-window %U",
            "MimeType=inode/directory;\nCategories=Utility;FileManager;",
        );
        t.put("home/.config/mimeapps.list", "[Default Applications]\nx-scheme-handler/http=firefox.desktop\nx-scheme-handler/https=firefox.desktop\ntext/html=firefox.desktop\n");
        let r = t.row("browser");
        assert_eq!(ids(&r), ["chromium.desktop", "firefox.desktop"]);
        assert_eq!(r.default.unwrap().name, "Firefox");
        assert_eq!(r.from, From::User);
        assert!(!r.mixed);
    }

    #[test]
    fn no_candidate_is_said_and_never_invented() {
        let t = Tree::new();
        t.sys(
            "org.gnome.Nautilus.desktop",
            "Files",
            "nautilus %U",
            "MimeType=inode/directory;\nCategories=Utility;FileManager;",
        );
        let r = t.row("mail");
        assert_eq!(r.candidates, Vec::<App>::new());
        assert_eq!(r.default, None);
        let j = serde_json::to_string(&r).unwrap();
        assert!(
            j.contains("\"default\":null") && j.contains("\"candidates\":[]"),
            "{j}"
        );
        assert_eq!(r.install, "mail");
    }

    #[test]
    fn a_users_choice_wins_over_the_systems_default() {
        let t = Tree::new();
        t.sys(
            "imv.desktop",
            "imv",
            "imv %F",
            "MimeType=image/png;image/jpeg;\nCategories=Graphics;Viewer;",
        );
        t.sys(
            "loupe.desktop",
            "Image Viewer",
            "loupe %U",
            "MimeType=image/png;image/jpeg;image/webp;\nCategories=Graphics;Viewer;",
        );
        t.put(
            "usr/share/applications/mimeapps.list",
            "[Default Applications]\nimage/png=loupe.desktop\nimage/jpeg=loupe.desktop\n",
        );
        let r = t.row("images");
        assert_eq!(r.default.unwrap().id, "loupe.desktop");
        assert_eq!(r.from, From::System);
        t.set("images", "imv");
        let r = t.row("images");
        assert_eq!(r.default.unwrap().id, "imv.desktop");
        assert_eq!(r.from, From::User);
        // The system's file is never touched.
        assert!(
            t.read("usr/share/applications/mimeapps.list")
                .contains("loupe")
        );
    }

    #[test]
    fn setting_writes_every_type_of_the_kind_and_keeps_every_other_line() {
        let t = Tree::new();
        t.sys("mpv.desktop", "mpv", "mpv -- %U", "MimeType=video/mp4;video/webm;video/x-matroska;video/quicktime;audio/mpeg;\nCategories=AudioVideo;Video;Player;");
        let before = "# mine\n[Default Applications]\ntext/plain=nvim.desktop\nvideo/mp4=old.desktop\n\n[Added Associations]\nvideo/mp4=old.desktop;\n\n[Removed Associations]\nvideo/webm=mpv.desktop;other.desktop;\n";
        t.put("home/.config/mimeapps.list", before);
        t.set("video", "mpv.desktop");
        let after = t.read("home/.config/mimeapps.list");
        for ty in [
            "video/mp4",
            "video/webm",
            "video/x-matroska",
            "video/quicktime",
        ] {
            assert!(
                after.contains(&format!("{ty}=mpv.desktop\n")),
                "{ty}: {after}"
            );
        }
        // Only the types the app opens beyond the kind's own.
        assert!(!after.contains("video/x-msvideo"), "{after}");
        // The music line is another kind's: untouched.
        assert!(!after.contains("audio/mpeg"));
        assert!(
            after.starts_with(
                "# mine\n[Default Applications]\ntext/plain=nvim.desktop\nvideo/mp4=mpv.desktop\n"
            ),
            "{after}"
        );
        assert!(after.contains("[Added Associations]\nvideo/mp4=old.desktop;\n"));
        // A removal of the chosen app is taken back; the other stays.
        assert!(
            after.contains("video/webm=other.desktop;\n")
                && !after.contains("video/webm=mpv.desktop;"),
            "{after}"
        );
        assert_eq!(
            after.matches("video/mp4=").count(),
            2,
            "one default line, one added: {after}"
        );
        assert!(!t.row("video").mixed);
    }

    #[test]
    fn a_file_missing_is_made_and_a_link_stays_a_link() {
        let t = Tree::new();
        t.sys(
            "nvim.desktop",
            "Neovim",
            "nvim %F",
            "Terminal=true\nMimeType=text/plain;text/markdown;\nCategories=Utility;TextEditor;",
        );
        t.set("editor", "nvim");
        assert!(
            t.read("home/.config/mimeapps.list")
                .starts_with("[Default Applications]\ntext/plain=nvim.desktop\n")
        );
        // Every text type, whatever the editor lists (all text is text).
        assert!(
            t.read("home/.config/mimeapps.list")
                .contains("application/json=nvim.desktop\n")
        );
        // Kept in someone's dotfiles behind a link.
        let real = t.root.join("dots/mimeapps.list");
        std::fs::create_dir_all(real.parent().unwrap()).unwrap();
        std::fs::write(&real, "[Default Applications]\nimage/png=x.desktop\n").unwrap();
        let link = t.root.join("home/.config/mimeapps.list");
        std::fs::remove_file(&link).unwrap();
        std::os::unix::fs::symlink(&real, &link).unwrap();
        t.set("editor", "nvim.desktop");
        assert!(
            std::fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        let text = std::fs::read_to_string(&real).unwrap();
        assert!(
            text.contains("image/png=x.desktop") && text.contains("text/plain=nvim.desktop"),
            "{text}"
        );
        // No temporary file left.
        let left: Vec<_> = std::fs::read_dir(t.root.join("dots"))
            .unwrap()
            .flatten()
            .collect();
        assert_eq!(left.len(), 1);
    }

    #[test]
    fn a_desktops_own_list_of_the_person_is_set_too_or_the_choice_would_not_take() {
        let t = Tree::new();
        t.sys(
            "zathura.desktop",
            "Zathura",
            "zathura %U",
            "MimeType=application/pdf;\nCategories=Office;Viewer;",
        );
        t.sys(
            "evince.desktop",
            "Document Viewer",
            "evince %U",
            "MimeType=application/pdf;\nCategories=Office;Viewer;",
        );
        t.put(
            "home/.config/hyprland-mimeapps.list",
            "[Default Applications]\napplication/pdf=evince.desktop\n",
        );
        assert_eq!(t.row("documents").default.unwrap().id, "evince.desktop");
        t.set("documents", "zathura");
        assert_eq!(t.row("documents").default.unwrap().id, "zathura.desktop");
        assert!(
            t.read("home/.config/hyprland-mimeapps.list")
                .contains("application/pdf=zathura.desktop")
        );
    }

    #[test]
    fn an_app_that_is_not_of_the_kind_or_not_installed_is_refused() {
        let t = Tree::new();
        t.sys("chromium.desktop", "Chromium", "chromium %U", BROWSER);
        t.sys("foot.desktop", "Foot", "foot", TERM);
        assert!(matches!(
            plan_set(&t.env, "browser", "foot"),
            Err(Refused::NotOne { .. })
        ));
        assert!(matches!(
            plan_set(&t.env, "terminal", "kitty"),
            Err(Refused::NotOne { .. })
        ));
        assert!(matches!(
            plan_set(&t.env, "nope", "foot"),
            Err(Refused::NoKind(_))
        ));
        let e = plan_set(&t.env, "mail", "chromium")
            .unwrap_err()
            .to_string();
        assert!(e.contains("none is installed"), "{e}");
        assert!(!t.root.join("home/.config/mimeapps.list").exists());
    }

    #[test]
    fn a_chosen_app_that_left_falls_back_and_is_named() {
        let t = Tree::new();
        t.sys("firefox.desktop", "Firefox", "firefox %u", BROWSER);
        t.put("home/.config/mimeapps.list", "[Default Applications]\nx-scheme-handler/http=chromium.desktop;firefox.desktop;\ntext/html=chromium.desktop\nx-scheme-handler/https=chromium.desktop\n");
        let r = t.row("browser");
        assert_eq!(r.default.unwrap().id, "firefox.desktop");
        assert_eq!(r.missing, "chromium.desktop");
        // http says Firefox; https and html fall to the one installed too.
        assert!(!r.mixed);
        let none = Tree::new();
        none.put(
            "home/.config/mimeapps.list",
            "[Default Applications]\nx-scheme-handler/http=chromium.desktop\n",
        );
        let why = plan_open(&none.env, "browser", None, None, &[]).unwrap_err();
        assert_eq!(
            why,
            Nothing::NoneFor {
                title: "Web browser",
                missing: "chromium.desktop".into()
            }
        );
        assert!(why.words().1.contains("online"));
    }

    #[test]
    fn a_kind_split_between_two_apps_is_mixed() {
        let t = Tree::new();
        t.sys("a.desktop", "A", "a %U", BROWSER);
        t.sys("b.desktop", "B", "b %U", BROWSER);
        t.put("home/.config/mimeapps.list", "[Default Applications]\nx-scheme-handler/http=a.desktop\nx-scheme-handler/https=b.desktop\ntext/html=a.desktop\n");
        assert!(t.row("browser").mixed);
        t.set("browser", "b");
        assert!(!t.row("browser").mixed);
    }

    #[test]
    fn flatpak_exports_are_read_even_when_the_session_does_not_list_them() {
        let t = Tree::new();
        t.app(
            "var/lib/flatpak/exports/share",
            "org.mozilla.firefox.desktop",
            "Firefox",
            "/usr/bin/flatpak run --branch=stable org.mozilla.firefox @@u %u @@",
            BROWSER,
        );
        t.app(
            "home/.local/share/flatpak/exports/share",
            "app.term.Term.desktop",
            "Term",
            "/usr/bin/flatpak run app.term.Term",
            TERM,
        );
        assert_eq!(ids(&t.row("browser")), ["org.mozilla.firefox.desktop"]);
        assert_eq!(ids(&t.row("terminal")), ["app.term.Term.desktop"]);
        // Listed already: once, where the session put it.
        let mut env = t.env.clone();
        env.data_dirs
            .insert(0, t.root.join("var/lib/flatpak/exports/share"));
        assert_eq!(
            env.data_search()
                .iter()
                .filter(
                    |d| d.ends_with("flatpak/exports/share") && d.starts_with(t.root.join("var"))
                )
                .count(),
            1
        );
        let s = plan_open(
            &t.env,
            "browser",
            None,
            None,
            &["https://example.org".into()],
        )
        .unwrap();
        assert_eq!(
            s.argv,
            [
                "/usr/bin/flatpak",
                "run",
                "--branch=stable",
                "org.mozilla.firefox",
                "@@u",
                "https://example.org",
                "@@"
            ]
        );
    }

    #[test]
    fn a_users_file_hides_the_systems_and_hidden_or_missing_programs_are_not_installed() {
        let t = Tree::new();
        t.sys("kitty.desktop", "kitty", "kitty", TERM);
        t.app(
            "home/.local/share",
            "kitty.desktop",
            "kitty",
            "kitty",
            "Hidden=true",
        );
        t.sys(
            "ghost.desktop",
            "Ghost",
            "ghost",
            &format!("{TERM}\nTryExec=ghost"),
        );
        assert_eq!(t.row("terminal").candidates, Vec::<App>::new());
        t.put("bin/ghost", "#!/bin/sh\n");
        std::fs::set_permissions(
            t.root.join("bin/ghost"),
            std::fs::Permissions::from_mode(0o755),
        )
        .unwrap();
        assert_eq!(ids(&t.row("terminal")), ["ghost.desktop"]);
    }

    #[test]
    fn the_terminal_is_the_first_in_the_persons_list_then_the_systems_then_simurvans() {
        let t = Tree::new();
        t.sys("foot.desktop", "Foot", "foot", TERM);
        t.sys("kitty.desktop", "kitty", "kitty", TERM);
        t.sys("Alacritty.desktop", "Alacritty", "alacritty", TERM);
        // Its server opens no window: never a choice.
        t.sys("foot-server.desktop", "Foot Server", "foot --server", TERM);
        let r = t.row("terminal");
        assert_eq!(r.default.as_ref().unwrap().id, "foot.desktop");
        assert_eq!(r.from, From::System);
        assert_eq!(
            ids(&r),
            ["Alacritty.desktop", "foot.desktop", "kitty.desktop"]
        );
        t.put("etc/xdg/xdg-terminals.list", "kitty.desktop\n");
        assert_eq!(t.row("terminal").default.unwrap().id, "kitty.desktop");
        t.put(
            "home/.config/xdg-terminals.list",
            "# mine\n-kitty.desktop\nnot-installed.desktop\nfoot.desktop:new-window\n",
        );
        let r = t.row("terminal");
        assert_eq!(r.default.unwrap().id, "foot.desktop");
        assert_eq!(r.from, From::User);
        assert_eq!(r.missing, "not-installed.desktop");
        t.set("terminal", "Alacritty");
        assert_eq!(
            t.read("home/.config/xdg-terminals.list"),
            "# mine\nAlacritty.desktop\n-kitty.desktop\nnot-installed.desktop\nfoot.desktop:new-window\n"
        );
        assert_eq!(t.row("terminal").default.unwrap().id, "Alacritty.desktop");
    }

    #[test]
    fn a_terminal_a_list_leaves_out_is_never_opened_by_a_list_below_or_the_fallback() {
        let t = Tree::new();
        t.sys("foot.desktop", "Foot", "foot", TERM);
        t.sys("kitty.desktop", "kitty", "kitty", TERM);
        t.put("home/.config/xdg-terminals.list", "-foot.desktop\n");
        // Simurvan's own terminal is left out: the next installed one.
        assert_eq!(t.row("terminal").default.unwrap().id, "kitty.desktop");
        // A list below that names it does not bring it back.
        t.put("etc/xdg/xdg-terminals.list", "foot.desktop\n");
        let r = t.row("terminal");
        assert_eq!(r.default.unwrap().id, "kitty.desktop");
        assert_eq!(r.from, From::None);
        // Later lines of the same list do not either.
        t.put(
            "home/.config/xdg-terminals.list",
            "-foot.desktop\nfoot.desktop\n",
        );
        assert_eq!(t.row("terminal").default.unwrap().id, "kitty.desktop");
        // Every terminal left out: none, never one it was told not to use.
        t.put(
            "home/.config/xdg-terminals.list",
            "-foot.desktop\n-kitty.desktop\n",
        );
        assert_eq!(t.row("terminal").default, None);
    }

    #[test]
    fn a_systems_removed_association_does_not_undo_the_persons_added_one() {
        let t = Tree::new();
        t.sys("chromium.desktop", "Chromium", "chromium %U", BROWSER);
        t.sys("firefox.desktop", "Firefox", "firefox %u", BROWSER);
        let types = "x-scheme-handler/http=firefox.desktop;\nx-scheme-handler/https=firefox.desktop;\ntext/html=firefox.desktop;\napplication/xhtml+xml=firefox.desktop;\n";
        t.put(
            "etc/xdg/mimeapps.list",
            &format!("[Removed Associations]\n{types}"),
        );
        // Below the person's file, removed: Chromium opens it.
        assert_eq!(t.row("browser").default.unwrap().id, "chromium.desktop");
        t.put(
            "home/.config/mimeapps.list",
            &format!("[Added Associations]\n{types}"),
        );
        assert_eq!(t.row("browser").default.unwrap().id, "firefox.desktop");
        // A removal in the person's own file still holds over the system's
        // added association.
        t.put(
            "etc/xdg/mimeapps.list",
            &format!("[Added Associations]\n{types}"),
        );
        t.put(
            "home/.config/mimeapps.list",
            &format!("[Removed Associations]\n{types}"),
        );
        assert_eq!(t.row("browser").default.unwrap().id, "chromium.desktop");
    }

    #[test]
    fn a_list_that_cannot_be_read_is_never_replaced() {
        let t = Tree::new();
        t.sys("firefox.desktop", "Firefox", "firefox %u", BROWSER);
        t.sys("foot.desktop", "Foot", "foot", TERM);
        // Not UTF-8: a comment in another encoding.
        let bytes: &[u8] = b"[Default Applications]\n# caf\xe9\nimage/png=x.desktop\n";
        for rel in [
            "home/.config/mimeapps.list",
            "home/.config/xdg-terminals.list",
        ] {
            let p = t.root.join(rel);
            std::fs::create_dir_all(p.parent().unwrap()).unwrap();
            std::fs::write(&p, bytes).unwrap();
        }
        let e = plan_set(&t.env, "browser", "firefox.desktop").unwrap_err();
        assert!(matches!(e, Refused::Unreadable { .. }), "{e}");
        assert!(e.to_string().contains("mimeapps.list"), "{e}");
        let e = plan_set(&t.env, "terminal", "foot.desktop").unwrap_err();
        assert!(matches!(e, Refused::Unreadable { .. }), "{e}");
        for rel in [
            "home/.config/mimeapps.list",
            "home/.config/xdg-terminals.list",
        ] {
            assert_eq!(std::fs::read(t.root.join(rel)).unwrap(), bytes);
        }
        // A missing file is only an empty one.
        std::fs::remove_file(t.root.join("home/.config/mimeapps.list")).unwrap();
        assert!(plan_set(&t.env, "browser", "firefox.desktop").is_ok());
    }

    #[test]
    fn a_link_to_a_link_is_followed_to_the_file() {
        let t = Tree::new();
        t.sys("firefox.desktop", "Firefox", "firefox %u", BROWSER);
        let real = t.root.join("dots/real/mimeapps.list");
        std::fs::create_dir_all(real.parent().unwrap()).unwrap();
        std::fs::write(&real, "[Default Applications]\nimage/png=x.desktop\n").unwrap();
        let mid = t.root.join("dots/mimeapps.list");
        std::os::unix::fs::symlink("real/mimeapps.list", &mid).unwrap();
        let link = t.root.join("home/.config/mimeapps.list");
        std::fs::create_dir_all(link.parent().unwrap()).unwrap();
        std::os::unix::fs::symlink(&mid, &link).unwrap();
        t.set("browser", "firefox.desktop");
        for l in [&link, &mid] {
            assert!(
                std::fs::symlink_metadata(l)
                    .unwrap()
                    .file_type()
                    .is_symlink(),
                "{}",
                l.display()
            );
        }
        let text = std::fs::read_to_string(&real).unwrap();
        assert!(
            text.contains("image/png=x.desktop") && text.contains("text/html=firefox.desktop"),
            "{text}"
        );
    }

    #[test]
    fn the_terminal_takes_a_folder_a_title_and_a_command_its_own_way() {
        let t = Tree::new();
        t.sys("foot.desktop", "Foot", "foot", TERM);
        let dir = Path::new("/home/a/My Work");
        let cmd = ["passwd".to_owned()];
        let s = plan_open(&t.env, "terminal", Some(dir), Some("Change password"), &cmd).unwrap();
        assert_eq!(
            s.argv,
            [
                "foot",
                "--title",
                "Change password",
                "--working-directory=/home/a/My Work",
                "--",
                "passwd"
            ]
        );
        assert_eq!(s.dir.as_deref(), Some(dir));
        let bare = plan_open(&t.env, "terminal", None, None, &[]).unwrap();
        assert_eq!(bare.argv, ["foot"]);
        let e = |exec: &str, extra: &str| {
            let (mut e, _) = parse_entry(&format!(
                "[Desktop Entry]\nType=Application\nName=T\nExec={exec}\n{extra}"
            ))
            .unwrap();
            e.id = "t.desktop".into();
            e
        };
        let run = ["htop".to_owned()];
        assert_eq!(
            terminal_argv(&e("alacritty", ""), Some(dir), None, &run),
            [
                "alacritty",
                "--working-directory=/home/a/My Work",
                "-e",
                "htop"
            ]
        );
        assert_eq!(
            terminal_argv(&e("kitty", ""), Some(dir), Some("T"), &run),
            ["kitty", "--title=T", "--directory=/home/a/My Work", "htop"]
        );
        assert_eq!(
            terminal_argv(&e("wezterm start --cwd .", ""), Some(dir), Some("T"), &run),
            ["wezterm", "start", "--cwd", ".", "--", "htop"]
        );
        // Any other terminal: -e, and the folder it is started in.
        assert_eq!(
            terminal_argv(&e("/opt/some/term", ""), Some(dir), Some("T"), &run),
            ["/opt/some/term", "-e", "htop"]
        );
        // Its own keys win.
        let own = e(
            "myterm --new",
            "X-TerminalArgExec=--\nX-TerminalArgDir=--dir\nX-TerminalArgTitle=--name=",
        );
        assert_eq!(
            terminal_argv(&own, Some(dir), Some("T"), &run),
            [
                "myterm",
                "--new",
                "--name=T",
                "--dir",
                "/home/a/My Work",
                "--",
                "htop"
            ]
        );
    }

    #[test]
    fn an_app_that_runs_in_a_terminal_opens_in_the_default_terminal() {
        let t = Tree::new();
        t.sys("foot.desktop", "Foot", "foot", TERM);
        t.sys("kitty.desktop", "kitty", "kitty", TERM);
        t.sys(
            "nvim.desktop",
            "Neovim",
            "nvim %F",
            "Terminal=true\nMimeType=text/plain;\nCategories=Utility;TextEditor;",
        );
        t.sys(
            "btop.desktop",
            "btop++",
            "btop",
            "Terminal=true\nCategories=System;Monitor;",
        );
        t.set("terminal", "kitty");
        let s = plan_open(&t.env, "editor", None, None, &["/tmp/a b.txt".into()]).unwrap();
        assert_eq!(s.argv, ["kitty", "--title=Neovim", "nvim", "/tmp/a b.txt"]);
        let s = plan_launch(&t.env, "btop", &[]).unwrap();
        assert_eq!(s.argv, ["kitty", "--title=btop++", "btop"]);
        assert_eq!(
            plan_launch(&t.env, "gone", &[]).unwrap_err(),
            Nothing::NoApp("gone.desktop".into())
        );
    }

    #[test]
    fn exec_lines_are_read_as_the_spec_says() {
        assert_eq!(unescape(r"a\sb\\c\tz\"), "a b\\c\tz\\");
        assert_eq!(unescape(r"keep\;"), "keep\\;");
        assert_eq!(
            exec_words(r#"sh -c "echo \"hi there\" \$HOME" x"#),
            ["sh", "-c", "echo \"hi there\" $HOME", "x"]
        );
        let (e, _) = parse_entry("[Desktop Entry]\nType=Application\nName=Files\nIcon=folder\nExec=nautilus --new-window %U %i %c --x=%f %d\n").unwrap();
        assert_eq!(
            app_argv(&e, &["/home/a".into(), "/tmp".into()]),
            [
                "nautilus",
                "--new-window",
                "/home/a",
                "/tmp",
                "--icon",
                "folder",
                "Files",
                "--x=/home/a"
            ]
        );
        assert_eq!(
            app_argv(&e, &[]),
            [
                "nautilus",
                "--new-window",
                "--icon",
                "folder",
                "Files",
                "--x="
            ]
        );
        let (n, _) =
            parse_entry("[Desktop Entry]\nType=Application\nName=N\nExec=noarg\n").unwrap();
        assert_eq!(app_argv(&n, &["x".into()]), ["noarg"]);
        // Not an app, or an action group's keys: not read as one.
        assert!(parse_entry("[Desktop Entry]\nType=Link\nName=L\nURL=x\n").is_none());
        let (a, _) = parse_entry("[Desktop Entry]\nType=Application\nName=A\nExec=a\n[Desktop Action new]\nName=New\nExec=a --new\n").unwrap();
        assert_eq!(a.exec, "a");
        assert_eq!(a.name, "A");
    }

    #[test]
    fn the_keys_say_when_apps_lua_names_their_own_app() {
        assert!(names_key(
            "simurvan.apps.terminal = \"kitty\"\n",
            "terminal"
        ));
        assert!(!names_key(
            "-- simurvan.apps.terminal = \"kitty\"\n",
            "terminal"
        ));
        assert!(!names_key(
            "simurvan.apps.terminalx = 1\nif simurvan.apps.terminal == x then end\n",
            "terminal"
        ));
        let t = Tree::new();
        t.put(
            "home/.config/simurvan/apps.lua",
            "-- Your apps\nsimurvan.apps.browser = \"firefox\"\n",
        );
        assert!(t.row("browser").keys_override);
        assert!(!t.row("terminal").keys_override);
        assert!(!t.row("mail").keys_override);
    }

    #[test]
    fn the_health_check_names_kinds_nothing_opens() {
        let t = Tree::new();
        t.sys("foot.desktop", "Foot", "foot", TERM);
        let (keyed, rest) = unopened(&t.env);
        assert_eq!(keyed, ["Web browser", "Text editor", "Files"]);
        assert!(rest.contains(&"Mail") && rest.contains(&"Archives"));
    }

    #[test]
    fn every_kind_has_its_words_and_a_core_inside_its_types() {
        for k in KINDS {
            assert!(!k.install.is_empty() && !k.title.is_empty());
            assert!(k.core.iter().all(|c| k.types.contains(c)), "{}", k.id);
            assert_eq!(k.core.is_empty(), k.id == "terminal");
        }
    }
}
