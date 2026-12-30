//! The update channel (ADR 0374): Stable, Release candidate or Edge, the
//! one way a machine chooses which Simurvan it follows.
//!
//! A channel is a release of the package repository: `stable` serves what
//! Saman released, `rc` the version he named as the next one, and Edge is
//! the `testing` release, which every merge to main reaches. The machine's
//! choice is `REPO_CHANNEL` in `/etc/simurvan/repo.conf`, over the packaged
//! repo.conf; `pacman-repo` writes the `[simurvan]` section from it.
//!
//! Nothing here ever installs an older version. pacman's upgrade (`-Su`)
//! never downgrades, so a machine that moves to a channel behind it keeps
//! what it has and moves on when that channel reaches it; `peek` says
//! which of the two a choice means before anything changes.

use crate::about_panel;
use crate::syncdb;
use serde::Serialize;
use simurvan_system::{Arch, Exec, Machine, update};
use std::cmp::Ordering;
use std::path::Path;
use std::process::ExitCode;

/// The machine's own repository choices (ADR 0240), over the packaged ones.
pub const LOCAL_CONF: &str = "etc/simurvan/repo.conf";
/// The packaged repo.conf (`pacman-repo` reads it beside itself, in
/// Simurvan's config/ on an installed system).
pub const PACKAGED_CONF: &str = "usr/share/simurvan/config/repo.conf";
const PACMAN_CONF: &str = "/etc/pacman.conf";
const PACMAN_REPO: &str = "/usr/share/simurvan/bin/pacman-repo";
const PACMAN_LOCK: &str = "var/lib/pacman/db.lck";

/// One of the three channels, in the order the menu shows them.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Channel {
    Stable,
    Rc,
    Edge,
}

impl Channel {
    pub const ALL: [Self; 3] = [Self::Stable, Self::Rc, Self::Edge];

    /// The word for it in commands and in the shell.
    #[must_use]
    pub const fn id(self) -> &'static str {
        match self {
            Self::Stable => "stable",
            Self::Rc => "rc",
            Self::Edge => "edge",
        }
    }

    /// Its name as the menu shows it.
    #[must_use]
    pub const fn title(self) -> &'static str {
        match self {
            Self::Stable => "Stable",
            Self::Rc => "Release candidate",
            Self::Edge => "Edge",
        }
    }

    /// The repository release that serves it (x86_64; aarch64 adds
    /// `-aarch64`, as `pacman-repo` does).
    #[must_use]
    pub const fn release(self) -> &'static str {
        match self {
            Self::Stable => "stable",
            Self::Rc => "rc",
            Self::Edge => "testing",
        }
    }

    /// A channel by its word, or by the release it reads: `testing` (and
    /// the old `nightly`, never served) is Edge.
    #[must_use]
    pub fn parse(word: &str) -> Option<Self> {
        match word.trim() {
            "stable" => Some(Self::Stable),
            "rc" => Some(Self::Rc),
            "edge" | "testing" | "nightly" => Some(Self::Edge),
            _ => None,
        }
    }
}

/// `KEY=value` of a repo.conf (bash `source`d), its last setting, unquoted.
#[must_use]
pub fn conf_value(text: &str, key: &str) -> Option<String> {
    let mut found = None;
    for l in text.lines() {
        let l = l.trim();
        if let Some(v) = l.strip_prefix(key).and_then(|r| r.strip_prefix('=')) {
            let v = v.split(" #").next().unwrap_or(v).trim();
            let v = v.trim_matches(|c| c == '"' || c == '\'');
            found = Some(v.to_owned());
        }
    }
    found
}

/// A key as `pacman-repo` sees it: the machine's file over the packaged one.
fn setting(root: &Path, key: &str) -> Option<String> {
    let read = |rel: &str| std::fs::read_to_string(root.join(rel)).unwrap_or_default();
    conf_value(&read(LOCAL_CONF), key).or_else(|| conf_value(&read(PACKAGED_CONF), key))
}

/// The channel the machine follows. A release no channel names (a test
/// repository, a hand-written one) is none of the three.
#[must_use]
pub fn current(root: &Path) -> Option<Channel> {
    setting(root, "REPO_CHANNEL")
        .as_deref()
        .and_then(Channel::parse)
}

/// `text` (a repo.conf) with its `REPO_CHANNEL=` lines made one line for
/// `release`, or the line added at its end.
#[must_use]
pub fn with_channel(text: &str, release: &str) -> String {
    let line = format!("REPO_CHANNEL={release}\n");
    let mut out = String::with_capacity(text.len() + line.len());
    let mut set = false;
    for l in text.lines() {
        if l.trim_start().starts_with("REPO_CHANNEL=") {
            if !set {
                out.push_str(&line);
                set = true;
            }
        } else {
            out.push_str(l);
            out.push('\n');
        }
    }
    if !set {
        out.push_str(&line);
    }
    out
}

/// The installed `simurvan` package's version, as pacman has it.
#[must_use]
pub fn installed(root: &Path) -> String {
    let db = root.join(about_panel::LOCAL_DB.trim_start_matches('/'));
    let (_, found) = about_panel::packages(&db, &["simurvan"]);
    found.into_iter().next().unwrap_or_default()
}

/// A package version as people read it: `0.2.0rc1.r12.gabc-1` is
/// `0.2.0-rc.1`; one it cannot read is shown as it is.
#[must_use]
pub fn shown(version: &str) -> String {
    let (release, _) = about_panel::simurvan_version(version);
    if release.is_empty() {
        about_panel::plain_version(version)
    } else {
        release
    }
}

/// pacman's own order of two versions (`vercmp`), or none when it cannot
/// be asked.
fn order<E: Exec>(exec: &E, a: &str, b: &str) -> Option<Ordering> {
    let out = exec.output("vercmp", &[a, b]).ok()?;
    let n: i32 = out.trim().parse().ok()?;
    Some(n.cmp(&0))
}

/// What choosing a channel would mean, read before anything changes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Peek {
    pub channel: String,
    pub title: String,
    /// The channel serves a Simurvan at all (no release candidate is
    /// named between releases).
    pub published: bool,
    /// The version it serves, as people read it.
    pub version: String,
    /// The version installed here, as people read it.
    pub have: String,
    /// `newer`: choosing it updates to `version`; `same`: nothing to get;
    /// `older`: the machine stays as it is until the channel reaches it.
    pub then: String,
}

/// The servers of `ch` on `m`, in pacman's order (`pacman-repo`): the
/// main host, each mirror, then the hosts that carry the channels only.
fn db_urls<E: Exec>(m: &Machine<E>, ch: Channel) -> Option<Vec<String>> {
    let base = setting(&m.root, "REPO_URL")?;
    let name = setting(&m.root, "REPO_NAME").unwrap_or_else(|| "simurvan".to_owned());
    let release = match m.arch {
        Arch::Aarch64 => format!("{}-aarch64", ch.release()),
        Arch::X86_64 => ch.release().to_owned(),
    };
    let mut hosts = vec![base];
    for key in ["REPO_MIRRORS", "CHANNEL_MIRRORS"] {
        if let Some(v) = setting(&m.root, key) {
            hosts.extend(v.split_whitespace().map(str::to_owned));
        }
    }
    Some(
        hosts
            .iter()
            .map(|h| format!("{}/{release}/{name}.db", h.trim_end_matches('/')))
            .collect(),
    )
}

/// A URL path with its `%XX` escapes decoded (a bad escape is kept as
/// written).
fn percent_decoded(raw: &str) -> String {
    let hex = |c: u8| char::from(c).to_digit(16);
    let b = raw.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if let (b'%', Some(&h), Some(&l)) = (b[i], b.get(i + 1), b.get(i + 2))
            && let (Some(h), Some(l)) = (hex(h), hex(l))
        {
            out.push(u8::try_from(h * 16 + l).unwrap_or(b'?'));
            i += 3;
            continue;
        }
        out.push(b[i]);
        i += 1;
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// A directory only this process can write, for the downloaded database:
/// root runs `channel set`, and a predictable name in the shared temporary
/// directory could be a symlink another user planted (review on #460).
/// Made with mode 0700 and a name that must not exist yet.
pub struct Scratch(std::path::PathBuf);
impl Scratch {
    /// # Errors
    ///
    /// No private directory could be made.
    pub fn new() -> Result<Self, String> {
        use std::os::unix::fs::DirBuilderExt as _;
        let base = std::env::temp_dir();
        let pid = std::process::id();
        for n in 0..64_u32 {
            let nanos = std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .map_or(0, |d| d.subsec_nanos());
            let dir = base.join(format!("simurvan-channel-{pid}-{nanos:x}-{n}"));
            match std::fs::DirBuilder::new().mode(0o700).create(&dir) {
                Ok(()) => return Ok(Self(dir)),
                Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
                Err(e) => return Err(format!("{}: {e}", dir.display())),
            }
        }
        Err("no private temporary directory could be made".into())
    }
    #[must_use]
    pub fn db(&self) -> std::path::PathBuf {
        self.0.join("channel.db")
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// One server's answer for a channel's database.
enum Fetched {
    /// Written to the scratch file.
    Got,
    /// This server has no such database (HTTP 404, or no such file).
    Missing,
    /// It could not be read (offline, a timeout, a server error): said.
    Failed(String),
}

fn fetch<E: Exec>(exec: &E, url: &str, at: &Path) -> Fetched {
    if let Some(raw) = url.strip_prefix("file://") {
        // As curl reads it: %20 is a space.
        let path = percent_decoded(raw);
        return match std::fs::copy(&path, at) {
            Ok(_) => Fetched::Got,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => Fetched::Missing,
            Err(e) => Fetched::Failed(format!("{path}: {e}")),
        };
    }
    let out = at.to_string_lossy();
    // No -f: the status says a missing database (404) apart from a server
    // that failed; curl's own failure (no network, DNS, a timeout) is an
    // error of its own.
    match exec.output(
        "curl",
        &[
            "-sSL",
            "--max-time",
            "20",
            "--retry",
            "2",
            "-o",
            &out,
            "-w",
            "%{http_code}",
            url,
        ],
    ) {
        Ok(code) => match code.trim() {
            "200" => Fetched::Got,
            "404" | "410" => Fetched::Missing,
            other => Fetched::Failed(format!("{url}: HTTP {other}")),
        },
        Err(e) => Fetched::Failed(format!("{url}: {e}")),
    }
}

/// Reads the channel's database (downloaded to `scratch`) for the
/// `simurvan` it serves, and says what choosing it would do here. Each
/// server is tried in pacman's order until one answers.
///
/// # Errors
///
/// No repository URL; no server could be read (offline, a timeout, a
/// server error: never said as "nothing published"); a database that is
/// there but cannot be read. A channel every reachable server says has no
/// database (none published) is not an error.
pub fn peek<E: Exec>(m: &Machine<E>, ch: Channel, scratch: &Path) -> Result<Peek, String> {
    let urls = db_urls(m, ch).ok_or("repo.conf names no REPO_URL")?;
    let have_raw = installed(&m.root);
    let mut p = Peek {
        channel: ch.id().to_owned(),
        title: ch.title().to_owned(),
        published: false,
        version: String::new(),
        have: shown(&have_raw),
        then: String::new(),
    };
    let mut failures = Vec::new();
    let mut got = false;
    for url in &urls {
        let _ = std::fs::remove_file(scratch);
        match fetch(&m.exec, url, scratch) {
            Fetched::Got => {
                got = true;
                break;
            }
            Fetched::Missing => {}
            Fetched::Failed(why) => failures.push(why),
        }
    }
    if !got {
        // Missing on every server that answered is "nothing published";
        // a server that could not be read leaves that unknown.
        return if failures.is_empty() {
            Ok(p)
        } else {
            Err(format!(
                "could not read {}: {}",
                ch.title(),
                failures.join("; ")
            ))
        };
    }
    let at = scratch.display();
    let raw = std::fs::read(scratch).map_err(|e| format!("{at}: {e}"))?;
    let pkgs = syncdb::read_db(ch.release(), &raw)?;
    let Some(pkg) = pkgs.into_iter().find(|x| x.name == "simurvan") else {
        return Ok(p);
    };
    p.published = true;
    p.version = shown(&pkg.version);
    let then = match order(&m.exec, &pkg.version, &have_raw) {
        Some(Ordering::Greater) => "newer",
        Some(Ordering::Equal) => "same",
        Some(Ordering::Less) => "older",
        None if have_raw.is_empty() => "newer",
        None => "",
    };
    then.clone_into(&mut p.then);
    Ok(p)
}

/// Moves `m` to `ch`: the machine's repo.conf names it, pacman.conf's
/// `[simurvan]` follows (`pacman-repo`), the databases are synced. The
/// update itself is `simurvan update`, as for any update.
///
/// Under the update lock (`lock_for_change`), so no update, recovery or
/// rollback runs beside it and two switches never interleave. The channel
/// must serve a Simurvan before anything is written (a channel with
/// nothing published, or one that cannot be read, is refused with the
/// machine untouched). A failed step puts everything back: the machine's
/// repo.conf as it was, `[simurvan]` written for it again and the
/// databases synced from it.
///
/// # Errors
///
/// The lock held (an update, a rollback, a pacman running), the channel
/// unpublished or unreadable, or a step failing (said, and undone).
pub fn set<E: Exec>(m: &Machine<E>, ch: Channel, scratch: &Path) -> Result<(), String> {
    if m.root.join(PACMAN_LOCK).exists() {
        return Err(
            "another install or update is running (pacman holds its lock); try again when it is done"
                .into(),
        );
    }
    let _lock = update::lock_for_change(m).map_err(|e| e.to_string())?;
    let probe = peek(m, ch, scratch);
    let _ = std::fs::remove_file(scratch);
    if !probe?.published {
        return Err(format!(
            "{} has nothing published yet; the channel is unchanged",
            ch.title()
        ));
    }
    let at = m.root.join(LOCAL_CONF);
    // Not there is empty; there but unreadable (not UTF-8, no access)
    // stops the switch: rewriting it would lose its other settings.
    let was = match std::fs::read_to_string(&at) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => return Err(format!("{}: {e}; the channel is unchanged", at.display())),
    };
    write_conf(&at, &with_channel(&was, ch.release()))?;
    let step = |program: &str, args: &[&str]| -> Result<(), String> {
        match m.exec.live(program, args) {
            Ok(0) => Ok(()),
            Ok(c) => Err(format!("{program} {} failed (exit {c})", args.join(" "))),
            Err(e) => Err(format!("{program}: {e}")),
        }
    };
    let undo = |e: String, sync_back: bool| -> String {
        let _ = write_conf(&at, &was);
        let back = step(PACMAN_REPO, &[PACMAN_CONF]).and_then(|()| {
            if sync_back {
                step("pacman", &["-Syy", "--noconfirm"])
            } else {
                Ok(())
            }
        });
        match back {
            Ok(()) => format!("{e}; the channel is unchanged"),
            Err(b) => format!(
                "{e}; putting the channel back also failed ({b}): run `sudo simurvan channel set` with the old channel"
            ),
        }
    };
    if let Err(e) = step(PACMAN_REPO, &[PACMAN_CONF]) {
        // pacman.conf was not written: the old choice and section again.
        return Err(undo(e, false));
    }
    // -yy: the new channel's database can be older than the one held
    // (back to Stable from Edge), and a plain -y would keep the old one.
    if let Err(e) = step("pacman", &["-Syy", "--noconfirm"]) {
        return Err(undo(e, true));
    }
    Ok(())
}

/// The whole file written at once (a temporary beside it, then renamed),
/// readable by everyone like the packaged one.
fn write_conf(at: &Path, text: &str) -> Result<(), String> {
    use std::io::Write as _;
    use std::os::unix::fs::PermissionsExt as _;
    let dir = at
        .parent()
        .ok_or_else(|| format!("{} has no folder", at.display()))?;
    std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let tmp = dir.join(".repo.conf.new");
    let mut f = std::fs::File::create(&tmp).map_err(|e| format!("{}: {e}", tmp.display()))?;
    f.write_all(text.as_bytes())
        .and_then(|()| f.sync_all())
        .map_err(|e| format!("{}: {e}", tmp.display()))?;
    std::fs::set_permissions(&tmp, std::fs::Permissions::from_mode(0o644))
        .map_err(|e| format!("{}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, at).map_err(|e| format!("{}: {e}", at.display()))
}

#[derive(Serialize)]
struct Now {
    channel: String,
    title: String,
    version: String,
    channels: Vec<Row>,
}
#[derive(Serialize)]
struct Row {
    id: &'static str,
    title: &'static str,
}

fn now_json(root: &Path) -> String {
    let ch = current(root);
    let now = Now {
        channel: ch.map(Channel::id).unwrap_or_default().to_owned(),
        title: ch.map(Channel::title).unwrap_or_default().to_owned(),
        version: shown(&installed(root)),
        channels: Channel::ALL
            .iter()
            .map(|c| Row {
                id: c.id(),
                title: c.title(),
            })
            .collect(),
    };
    serde_json::to_string(&now).unwrap_or_default()
}

/// `simurvan channel [--json]`: the channel followed and the version here.
pub fn get_cmd(json: bool) -> ExitCode {
    let root = Path::new("/");
    if json {
        say!("{}", now_json(root));
    } else {
        let ch = current(root).map_or("none of the three", Channel::title);
        say!("Simurvan {} · {ch}", shown(&installed(root)));
    }
    ExitCode::SUCCESS
}

/// `simurvan channel peek NAME [--json]`.
pub fn peek_cmd(name: &str, json: bool) -> ExitCode {
    let Some(ch) = Channel::parse(name) else {
        tell!("error: no channel {name}: stable, rc or edge");
        return ExitCode::from(crate::EXIT_USAGE);
    };
    let m = Machine::system();
    let r = Scratch::new().and_then(|dir| peek(&m, ch, &dir.db()));
    match r {
        Ok(p) if json => {
            say!("{}", serde_json::to_string(&p).unwrap_or_default());
            ExitCode::SUCCESS
        }
        Ok(p) if !p.published => {
            say!("{} serves no Simurvan now", p.title);
            ExitCode::SUCCESS
        }
        Ok(p) => {
            say!(
                "{}: Simurvan {} (here {}, {})",
                p.title,
                p.version,
                p.have,
                p.then
            );
            ExitCode::SUCCESS
        }
        Err(e) => {
            tell!("{e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

/// `simurvan channel set NAME`. Needs root.
pub fn set_cmd(name: &str) -> ExitCode {
    let Some(ch) = Channel::parse(name) else {
        tell!("error: no channel {name}: stable, rc or edge");
        return ExitCode::from(crate::EXIT_USAGE);
    };
    let m = Machine::system();
    if !m.is_root() {
        tell!("error: changing the channel needs root: run it with sudo");
        return ExitCode::from(crate::EXIT_USAGE);
    }
    let r = Scratch::new().and_then(|dir| set(&m, ch, &dir.db()));
    match r {
        Ok(()) => {
            say!("{}: simurvan update moves to it", ch.title());
            ExitCode::SUCCESS
        }
        Err(e) => {
            tell!("{e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

#[cfg(test)]
#[allow(clippy::unwrap_used, reason = "test fixtures")]
mod tests {
    use super::*;
    use std::cell::RefCell;

    /// Answers each program line from its table; records them.
    struct Script {
        answers: Vec<(String, String)>,
        db: Option<Vec<u8>>,
        codes: Vec<(String, String)>,
        live: i32,
        live_fail: Vec<String>,
        ran: RefCell<Vec<String>>,
    }
    impl Script {
        fn new(answers: &[(&str, &str)], db: Option<Vec<u8>>, live: i32) -> Self {
            Self {
                answers: answers
                    .iter()
                    .map(|(k, v)| ((*k).to_owned(), (*v).to_owned()))
                    .collect(),
                db,
                codes: Vec::new(),
                live,
                live_fail: Vec::new(),
                ran: RefCell::new(Vec::new()),
            }
        }
        fn code(mut self, url: &str, code: &str) -> Self {
            self.codes.push((url.to_owned(), code.to_owned()));
            self
        }
        /// `live` lines (program and arguments) that exit 1.
        fn live_fails(mut self, line: &str) -> Self {
            self.live_fail.push(line.to_owned());
            self
        }
        fn ran(&self) -> Vec<String> {
            self.ran.borrow().clone()
        }
    }
    fn failed(program: &str) -> simurvan_system::Error {
        simurvan_system::Error::Failed {
            program: program.to_owned(),
            code: Some(1),
            stderr: String::new(),
        }
    }
    impl Exec for Script {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let line = format!("{program} {}", args.join(" "));
            self.ran.borrow_mut().push(line.clone());
            if program == "curl" {
                // `-o FILE ... URL`: per URL its answer ("200", "404",
                // "503", or "fail" for curl's own failure), else the
                // database when there is one and 404 when not.
                let url = args.last().copied().unwrap_or_default();
                let code = self
                    .codes
                    .iter()
                    .find(|(u, _)| url.contains(u.as_str()))
                    .map_or_else(
                        || {
                            if self.db.is_some() {
                                "200".to_owned()
                            } else {
                                "404".to_owned()
                            }
                        },
                        |(_, c)| c.clone(),
                    );
                if code == "fail" {
                    return Err(failed(program));
                }
                if code == "200" {
                    let at = args.iter().position(|a| *a == "-o").unwrap();
                    std::fs::write(args[at + 1], self.db.as_ref().unwrap()).unwrap();
                }
                return Ok(code);
            }
            self.answers
                .iter()
                .find(|(k, _)| *k == line)
                .map(|(_, v)| v.clone())
                .ok_or_else(|| failed(program))
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
            let line = format!("{program} {}", args.join(" "));
            self.ran.borrow_mut().push(line.clone());
            if self.live_fail.contains(&line) {
                return Ok(1);
            }
            Ok(if program == "pacman" { 0 } else { self.live })
        }
    }

    fn machine(root: &Path, exec: Script, arch: Arch) -> Machine<Script> {
        Machine {
            root: root.to_path_buf(),
            exec,
            arch,
        }
    }
    fn installed_pkg(root: &Path, version: &str) {
        let d = root.join(format!("var/lib/pacman/local/simurvan-{version}"));
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(
            d.join("desc"),
            format!("%NAME%\nsimurvan\n\n%VERSION%\n{version}\n"),
        )
        .unwrap();
    }
    fn packaged(root: &Path, text: &str) {
        std::fs::create_dir_all(root.join("usr/share/simurvan/config")).unwrap();
        std::fs::write(root.join(PACKAGED_CONF), text).unwrap();
    }
    fn db_with(version: &str) -> Vec<u8> {
        let desc = format!(
            "%FILENAME%\nsimurvan-{version}-x86_64.pkg.tar.zst\n\n%NAME%\nsimurvan\n\n%VERSION%\n{version}\n\n%DESC%\nSimurvan\n\n%CSIZE%\n10\n\n%ISIZE%\n20\n"
        );
        let path = format!("simurvan-{version}/desc");
        syncdb::tests::gz(&syncdb::tests::tar(&[(path.as_str(), desc.as_str())]))
    }

    #[test]
    fn the_three_channels_and_the_releases_they_read() {
        assert_eq!(
            Channel::ALL.map(|c| (c.id(), c.release())),
            [("stable", "stable"), ("rc", "rc"), ("edge", "testing")]
        );
        assert_eq!(Channel::parse("testing"), Some(Channel::Edge));
        assert_eq!(Channel::parse("nightly"), Some(Channel::Edge));
        assert_eq!(Channel::parse("beta"), None);
    }

    #[test]
    fn the_machines_choice_wins_over_the_packaged_one() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        assert_eq!(current(root), None);
        packaged(root, "REPO_URL=https://x/r\nREPO_CHANNEL=testing\n");
        assert_eq!(current(root), Some(Channel::Edge));
        std::fs::create_dir_all(root.join("etc/simurvan")).unwrap();
        std::fs::write(
            root.join(LOCAL_CONF),
            "MULTILIB=off\nREPO_CHANNEL=\"stable\" # mine\n",
        )
        .unwrap();
        assert_eq!(current(root), Some(Channel::Stable));
        std::fs::write(root.join(LOCAL_CONF), "REPO_CHANNEL=local-test\n").unwrap();
        assert_eq!(current(root), None, "a release no channel names");
    }

    #[test]
    fn the_channel_line_is_set_once_and_the_rest_kept() {
        assert_eq!(with_channel("", "rc"), "REPO_CHANNEL=rc\n");
        assert_eq!(
            with_channel(
                "MULTILIB=off\nREPO_CHANNEL=stable\n# x\nREPO_CHANNEL=testing\n",
                "rc"
            ),
            "MULTILIB=off\nREPO_CHANNEL=rc\n# x\n"
        );
    }

    #[test]
    fn versions_read_as_people_read_them() {
        assert_eq!(shown("0.2.0rc1.r12.gabcdef12-1"), "0.2.0-rc.1");
        assert_eq!(shown("0.1.0-1"), "0.1.0");
        assert_eq!(shown(""), "");
    }

    /// A machine whose repo.conf points at `https://h/r` and has `local`.
    fn switchable(root: &Path, local: &str) {
        packaged(
            root,
            "REPO_NAME=simurvan\nREPO_URL=https://h/r\nREPO_CHANNEL=stable\n",
        );
        std::fs::create_dir_all(root.join("etc/simurvan")).unwrap();
        std::fs::write(root.join(LOCAL_CONF), local).unwrap();
        installed_pkg(root, "0.1.0-1");
    }
    fn published() -> Script {
        Script::new(
            &[("vercmp 0.2.0rc1.r1.gabc-1 0.1.0-1", "1\n")],
            Some(db_with("0.2.0rc1.r1.gabc-1")),
            0,
        )
    }
    fn live_lines(m: &Machine<Script>) -> Vec<String> {
        m.exec
            .ran()
            .into_iter()
            .filter(|l| !l.starts_with("curl ") && !l.starts_with("vercmp "))
            .collect()
    }

    #[test]
    fn setting_a_channel_writes_it_then_the_section_then_syncs() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "MULTILIB=on\n");
        let m = machine(root, published(), Arch::X86_64);
        set(&m, Channel::Rc, &root.join("probe.db")).unwrap();
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_CONF)).unwrap(),
            "MULTILIB=on\nREPO_CHANNEL=rc\n"
        );
        assert!(
            m.exec.ran()[0].starts_with("curl "),
            "read first: {:?}",
            m.exec.ran()
        );
        assert_eq!(
            live_lines(&m),
            [
                "/usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
                "pacman -Syy --noconfirm"
            ]
        );
    }

    #[test]
    fn a_channel_with_nothing_published_or_unreadable_is_refused_untouched() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "REPO_CHANNEL=stable\n");
        // Nothing published (404): refused, nothing written or run.
        let m = machine(root, Script::new(&[], None, 0), Arch::X86_64);
        let e = set(&m, Channel::Rc, &root.join("probe.db")).unwrap_err();
        assert!(e.contains("nothing published"), "{e}");
        // Offline: refused too, and said as a failure to read.
        let m = machine(root, published().code("https://h/r", "fail"), Arch::X86_64);
        let e = set(&m, Channel::Rc, &root.join("probe.db")).unwrap_err();
        assert!(e.contains("could not read"), "{e}");
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_CONF)).unwrap(),
            "REPO_CHANNEL=stable\n"
        );
        assert!(live_lines(&m).is_empty(), "{:?}", m.exec.ran());
    }

    #[test]
    fn a_refused_section_puts_the_choice_back_and_a_running_pacman_stops_it() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "REPO_CHANNEL=stable\n");
        // pacman-repo refuses (a -nonfree package this channel lacks).
        let m = machine(
            root,
            published().live_fails("/usr/share/simurvan/bin/pacman-repo /etc/pacman.conf"),
            Arch::X86_64,
        );
        assert!(
            set(&m, Channel::Rc, &root.join("p.db"))
                .unwrap_err()
                .contains("pacman-repo")
        );
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_CONF)).unwrap(),
            "REPO_CHANNEL=stable\n"
        );
        assert!(
            !live_lines(&m).iter().any(|l| l.starts_with("pacman ")),
            "no sync"
        );
        std::fs::create_dir_all(root.join("var/lib/pacman")).unwrap();
        std::fs::write(root.join(PACMAN_LOCK), "").unwrap();
        let m = machine(root, published(), Arch::X86_64);
        assert!(
            set(&m, Channel::Edge, &root.join("p.db"))
                .unwrap_err()
                .contains("lock")
        );
        assert!(m.exec.ran().is_empty(), "nothing ran");
    }

    #[test]
    fn a_failed_sync_puts_the_old_channel_back_whole() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "REPO_CHANNEL=stable\n");
        let m = machine(
            root,
            Script::new(
                &[("vercmp 0.2.0rc1.r1.gabc-1 0.1.0-1", "1\n")],
                Some(db_with("0.2.0rc1.r1.gabc-1")),
                0,
            )
            .live_fails("pacman -Syy --noconfirm"),
            Arch::X86_64,
        );
        let e = set(&m, Channel::Rc, &root.join("p.db")).unwrap_err();
        assert!(e.contains("pacman -Syy"), "{e}");
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_CONF)).unwrap(),
            "REPO_CHANNEL=stable\n"
        );
        // The section written again for the old choice, and synced again.
        assert_eq!(
            live_lines(&m),
            [
                "/usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
                "pacman -Syy --noconfirm",
                "/usr/share/simurvan/bin/pacman-repo /etc/pacman.conf",
                "pacman -Syy --noconfirm"
            ]
        );
    }

    #[test]
    fn a_switch_waits_for_no_update_it_refuses_while_one_holds_the_lock() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "REPO_CHANNEL=stable\n");
        let holder = machine(root, Script::new(&[], None, 0), Arch::X86_64);
        let _held = update::lock_for_change(&holder).unwrap();
        let m = machine(root, published(), Arch::X86_64);
        assert!(set(&m, Channel::Rc, &root.join("p.db")).is_err());
        assert!(
            m.exec.ran().is_empty(),
            "nothing read or run: {:?}",
            m.exec.ran()
        );
        assert_eq!(
            std::fs::read_to_string(root.join(LOCAL_CONF)).unwrap(),
            "REPO_CHANNEL=stable\n"
        );
    }

    #[test]
    fn peeking_says_what_a_channel_would_do_here() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        packaged(
            root,
            "REPO_NAME=simurvan\nREPO_URL=https://h/r/\nREPO_CHANNEL=stable\n",
        );
        installed_pkg(root, "0.1.0-1");
        let scratch = root.join("peek.db");
        let newer = "0.2.0rc1.r40.gabcdef12-1";
        let m = machine(
            root,
            Script::new(
                &[(&format!("vercmp {newer} 0.1.0-1"), "1\n")],
                Some(db_with(newer)),
                0,
            ),
            Arch::X86_64,
        );
        let p = peek(&m, Channel::Rc, &scratch).unwrap();
        assert_eq!(
            (
                p.published,
                p.version.as_str(),
                p.have.as_str(),
                p.then.as_str()
            ),
            (true, "0.2.0-rc.1", "0.1.0", "newer")
        );
        assert!(
            m.exec.ran()[0].ends_with("https://h/r/rc/simurvan.db"),
            "{:?}",
            m.exec.ran()
        );
        // Back to a channel behind this machine: it waits, never downgrades.
        let m = machine(
            root,
            Script::new(
                &[("vercmp 0.0.9-1 0.1.0-1", "-1\n")],
                Some(db_with("0.0.9-1")),
                0,
            ),
            Arch::Aarch64,
        );
        let p = peek(&m, Channel::Stable, &scratch).unwrap();
        assert_eq!(p.then, "older");
        assert!(m.exec.ran()[0].ends_with("/stable-aarch64/simurvan.db"));
    }

    #[test]
    fn a_channel_with_nothing_published_is_said_so_not_failed() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        packaged(root, "REPO_URL=https://h/r\n");
        let m = machine(root, Script::new(&[], None, 0), Arch::X86_64);
        let p = peek(&m, Channel::Rc, &root.join("x.db")).unwrap();
        assert!(!p.published && p.version.is_empty() && p.then.is_empty());
        // Offline, or a server error: an error, never "nothing published".
        for code in ["fail", "503"] {
            let m = machine(
                root,
                Script::new(&[], None, 0).code("https://h/r", code),
                Arch::X86_64,
            );
            let e = peek(&m, Channel::Rc, &root.join("x.db")).unwrap_err();
            assert!(e.contains("could not read Release candidate"), "{e}");
        }
        let none = tempfile::tempdir().unwrap();
        let m = machine(none.path(), Script::new(&[], None, 0), Arch::X86_64);
        assert!(
            peek(&m, Channel::Rc, &none.path().join("x.db")).is_err(),
            "no REPO_URL"
        );
    }

    #[test]
    fn a_mirror_answers_when_the_main_host_cannot() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        packaged(
            root,
            "REPO_URL=https://main/r\nREPO_MIRRORS=\"\"\nCHANNEL_MIRRORS=\"https://mirror/r\"\n",
        );
        installed_pkg(root, "0.1.0-1");
        let m = machine(
            root,
            Script::new(
                &[("vercmp 0.1.1-1 0.1.0-1", "1\n")],
                Some(db_with("0.1.1-1")),
                0,
            )
            .code("https://main/", "fail"),
            Arch::X86_64,
        );
        let p = peek(&m, Channel::Stable, &root.join("x.db")).unwrap();
        assert!(p.published && p.then == "newer", "{p:?}");
        let urls: Vec<String> = m
            .exec
            .ran()
            .into_iter()
            .filter(|l| l.starts_with("curl "))
            .collect();
        assert!(
            urls[0].ends_with("https://main/r/stable/simurvan.db"),
            "{urls:?}"
        );
        assert!(
            urls[1].ends_with("https://mirror/r/stable/simurvan.db"),
            "{urls:?}"
        );
    }

    #[test]
    fn a_file_url_is_read_as_curl_reads_it() {
        assert_eq!(
            percent_decoded("/srv/channel%20mirror/rc/simurvan.db"),
            "/srv/channel mirror/rc/simurvan.db"
        );
        assert_eq!(percent_decoded("/a%2"), "/a%2");
        assert_eq!(percent_decoded("/a%zz"), "/a%zz");
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let srv = root.join("channel mirror/stable");
        std::fs::create_dir_all(&srv).unwrap();
        std::fs::write(srv.join("simurvan.db"), db_with("0.1.1-1")).unwrap();
        let base = format!("file://{}", root.join("channel%20mirror").display());
        packaged(root, &format!("REPO_URL={base}\n"));
        installed_pkg(root, "0.1.0-1");
        let m = machine(
            root,
            Script::new(&[("vercmp 0.1.1-1 0.1.0-1", "1\n")], None, 0),
            Arch::X86_64,
        );
        let p = peek(&m, Channel::Stable, &root.join("x.db")).unwrap();
        assert!(p.published && p.then == "newer", "{p:?}");
    }

    #[test]
    fn an_unreadable_repo_conf_stops_the_switch_untouched() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        switchable(root, "");
        std::fs::write(root.join(LOCAL_CONF), b"# caf\xe9\nMULTILIB=off\n").unwrap();
        let m = machine(root, published(), Arch::X86_64);
        let e = set(&m, Channel::Rc, &root.join("p.db")).unwrap_err();
        assert!(e.contains("unchanged"), "{e}");
        assert_eq!(
            std::fs::read(root.join(LOCAL_CONF)).unwrap(),
            b"# caf\xe9\nMULTILIB=off\n"
        );
        assert!(live_lines(&m).is_empty(), "{:?}", m.exec.ran());
    }

    #[test]
    fn the_download_goes_to_a_private_directory_gone_after() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = Scratch::new().unwrap();
        let at = dir.db();
        let parent = at.parent().unwrap().to_path_buf();
        assert_eq!(
            std::fs::metadata(&parent).unwrap().permissions().mode() & 0o777,
            0o700
        );
        let other = Scratch::new().unwrap();
        assert_ne!(other.db(), at, "a fresh directory each time");
        drop(dir);
        assert!(!parent.exists());
    }

    #[test]
    fn the_shell_reads_the_channel_and_the_version_here() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        packaged(root, "REPO_CHANNEL=testing\n");
        installed_pkg(root, "0.1.0alpha2.r1500.gabcdef12-1");
        let v: serde_json::Value = serde_json::from_str(&now_json(root)).unwrap();
        assert_eq!(v["channel"], "edge");
        assert_eq!(v["title"], "Edge");
        assert_eq!(v["version"], "0.1.0-alpha.2");
        assert_eq!(v["channels"].as_array().unwrap().len(), 3);
    }
}
