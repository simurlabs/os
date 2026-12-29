//! What an update is doing, as lines a reader takes apart (ADR 0338).
//!
//! Off unless [`enable`] was called (`simurvan update --progress`, which
//! the Updates panel runs). Each step is one line on standard output,
//! `simurvan-progress {json}`, between pacman's own lines; a terminal run
//! prints none. The download and the install are watched from the side,
//! never from pacman's words: the download by the package files growing
//! in pacman's caches, the install by the `[ALPM]` lines pacman writes to
//! its log as each package is done, which are English in every locale.

use std::collections::VecDeque;
use std::io::Write as _;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

/// The word every progress line starts with.
pub const PREFIX: &str = "simurvan-progress ";

static ON: AtomicBool = AtomicBool::new(false);
/// How many packages the transaction is expected to touch.
static EXPECTED: AtomicUsize = AtomicUsize::new(0);

/// The packages the watched transaction finished, in order.
static TOUCHED: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// The packages the watched transaction finished.
#[must_use]
pub fn touched() -> Vec<String> {
    TOUCHED.lock().map(|t| t.clone()).unwrap_or_default()
}

/// The package that holds the desktop shell (and every other Simurvan
/// file): when an update changes it, the shell starts again on it.
pub const SHELL_PACKAGE: &str = "simurvan";

/// Why the new system needs a restart to be the one running, or none
/// (ADR 0338): only for what nothing short of a restart brings in. A new
/// kernel (`kernel`: the running one's modules are gone), new processor
/// microcode (`microcode`: loaded only at boot), or a new NVIDIA driver
/// (`graphics`: its kernel module and its libraries must match, and the
/// module in use cannot be replaced while the desktop draws with it).
/// Everything else starts new the next time it starts: an app when it is
/// opened again, the shell at once, the desktop at the next login.
#[must_use]
pub fn reboot_reason(kernel: bool, touched: &[String]) -> Option<&'static str> {
    if kernel {
        return Some("kernel");
    }
    if touched
        .iter()
        .any(|p| p == "intel-ucode" || p == "amd-ucode")
    {
        return Some("microcode");
    }
    if touched.iter().any(|p| p.starts_with("nvidia")) {
        return Some("graphics");
    }
    None
}

/// The update's last line, when progress is on: whether a restart is
/// needed and why ([`reboot_reason`]), and whether the shell was changed.
pub fn finish(kernel: bool) {
    if !enabled() {
        return;
    }
    let t = touched();
    line(
        &serde_json::json!({
            "step": "done",
            "reboot": reboot_reason(kernel, &t),
            "shell": t.iter().any(|p| p == SHELL_PACKAGE),
        })
        .to_string(),
    );
}

/// The packages the transaction brings, as far as is known before it.
static INCOMING: Mutex<Vec<String>> = Mutex::new(Vec::new());

/// The transaction brings `names`: so many packages to install.
pub fn expect(names: Vec<String>) {
    EXPECTED.store(names.len(), Ordering::SeqCst);
    if let Ok(mut i) = INCOMING.lock() {
        *i = names;
    }
}

/// A retry holds `held` back (`--ignore a,b`, review on #397): it installs
/// what is left of the packages expected, and counts only those.
pub fn hold_back(held: &str) {
    let held: Vec<&str> = held.split(',').map(str::trim).collect();
    let left = INCOMING.lock().map_or(0, |mut i| {
        i.retain(|n| !held.contains(&n.as_str()));
        i.len()
    });
    EXPECTED.store(left, Ordering::SeqCst);
}

/// The packages the next install pass installs, as far as is known: what
/// the transaction brings less what a retry holds back.
#[must_use]
pub fn incoming() -> Vec<String> {
    INCOMING.lock().map(|i| i.clone()).unwrap_or_default()
}

/// How many packages the next install pass expects.
#[must_use]
pub fn expected() -> usize {
    EXPECTED.load(Ordering::SeqCst)
}

/// Print progress lines from now on.
pub fn enable() {
    ON.store(true, Ordering::SeqCst);
}

/// Whether progress lines are printed.
#[must_use]
pub fn enabled() -> bool {
    ON.load(Ordering::SeqCst)
}

/// One step of an update.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Step {
    /// The package lists are being brought up to date.
    Sync,
    /// So many bytes of the packages are downloaded, of so many, at
    /// `speed` bytes a second over the last seconds ([`Rate`], ADR 0368);
    /// and each package whose download moved since the last line, with its
    /// bytes. Its line also says the bytes `left`.
    Download {
        done: u64,
        total: u64,
        speed: u64,
        files: Vec<(String, u64)>,
    },
    /// The packages the download brings, in the order pacman takes them,
    /// each with its size and (ADR 0369) its versions, installed and
    /// coming: said once, before the first byte.
    Queue(Vec<Incoming>),
    /// The packages the install pass about to start installs (ADR 0369):
    /// a retry's leave out what it holds back. Said before the pass's first
    /// line; empty when not known.
    Targets(Vec<String>),
    /// The snapshot from before the update is being taken.
    Snapshot,
    /// So many packages are installed (or removed), of so many; the one
    /// just done (a line for each package).
    Install {
        done: usize,
        total: usize,
        package: String,
        /// Where pacman is in its transaction (ADR 0368).
        phase: Phase,
    },
    /// The new system is being checked.
    Check,
}

/// Where pacman is in a transaction (ADR 0368), read from its log: its
/// packages checked and its hooks before the first change (`verify`), the
/// packages themselves (`install`), then the hooks after them (`hooks`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Verify,
    Install,
    Hooks,
}

impl Phase {
    /// The phase as its line says it.
    #[must_use]
    pub const fn word(self) -> &'static str {
        match self {
            Self::Verify => "verify",
            Self::Install => "install",
            Self::Hooks => "hooks",
        }
    }
}

/// The phase one line of pacman's log starts: `[ALPM] transaction started`
/// (libalpm logs it once its packages are checked, before the first
/// change), a hook run (`[ALPM] running '...'`) or `[ALPM] transaction
/// completed`. Any other line starts none.
#[must_use]
pub fn log_phase(line: &str) -> Option<Phase> {
    let rest = line.split("] [ALPM] ").nth(1)?;
    if rest.starts_with("transaction started") {
        Some(Phase::Install)
    } else if rest.starts_with("running '") || rest.starts_with("transaction completed") {
        Some(Phase::Hooks)
    } else {
        None
    }
}

/// The download's speed over the last seconds (ADR 0368): readings of the
/// bytes downloaded so far, and the bytes a second between the oldest one
/// still in the window and the newest. A count that went back (a file
/// started again from another mirror) starts the readings afresh.
#[derive(Debug)]
pub struct Rate {
    window: Duration,
    seen: VecDeque<(Instant, u64)>,
}

impl Rate {
    #[must_use]
    pub const fn new(window: Duration) -> Self {
        Self {
            window,
            seen: VecDeque::new(),
        }
    }

    /// Add the reading `done` at `at`; the speed in bytes a second.
    pub fn push(&mut self, at: Instant, done: u64) -> u64 {
        if self.seen.back().is_some_and(|&(_, b)| b > done) {
            self.seen.clear();
        }
        self.seen.push_back((at, done));
        while self
            .seen
            .get(1)
            .is_some_and(|&(t, _)| at.saturating_duration_since(t) >= self.window)
        {
            self.seen.pop_front();
        }
        let Some(&(t0, b0)) = self.seen.front() else {
            return 0;
        };
        let secs = at.saturating_duration_since(t0).as_secs_f64();
        if secs <= 0.0 {
            return 0;
        }
        #[allow(
            clippy::cast_precision_loss,
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "a speed in bytes a second, far below 2^52, never negative"
        )]
        let speed = ((done - b0) as f64 / secs).round() as u64;
        speed
    }
}

/// The window the download's speed is measured over.
const RATE_WINDOW: Duration = Duration::from_secs(3);

impl Step {
    /// The step as its line, without the prefix.
    #[must_use]
    pub fn json(&self) -> String {
        match self {
            Self::Sync => serde_json::json!({ "step": "sync" }),
            Self::Download {
                done,
                total,
                speed,
                files,
            } => {
                let files: serde_json::Map<String, serde_json::Value> = files
                    .iter()
                    .map(|(n, b)| (n.clone(), (*b).into()))
                    .collect();
                serde_json::json!({
                    "step": "download", "done": done, "total": total,
                    "speed": speed, "left": total.saturating_sub(*done), "files": files
                })
            }
            Self::Queue(list) => serde_json::json!({
                "step": "queue",
                "packages": list
                    .iter()
                    .map(|i| serde_json::json!({
                        "name": i.name, "size": i.size, "from": i.from, "to": i.version
                    }))
                    .collect::<Vec<_>>(),
            }),
            Self::Targets(names) => serde_json::json!({ "step": "targets", "packages": names }),
            Self::Snapshot => serde_json::json!({ "step": "snapshot" }),
            Self::Install {
                done,
                total,
                package,
                phase,
            } => serde_json::json!({
                "step": "install", "done": done, "total": total, "package": package,
                "phase": phase.word()
            }),
            Self::Check => serde_json::json!({ "step": "check" }),
        }
        .to_string()
    }
}

/// Say `step`, when progress is on.
pub fn step(step: &Step) {
    if enabled() {
        line(&step.json());
    }
}

/// One progress line, flushed at once (the reader shows it as it comes).
/// It starts on a line of its own even when pacman, writing to the same
/// output, left one unfinished: the reader skips the empty line this may
/// leave.
pub fn line(json: &str) {
    let mut out = std::io::stdout().lock();
    let _ = write!(out, "\n{PREFIX}{json}\n");
    let _ = out.flush();
}

/// A package the update downloads: its name, the version coming and the
/// one installed now ("" when it is not installed, ADR 0369), its file's
/// name and its size.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Incoming {
    pub name: String,
    pub version: String,
    pub from: String,
    pub file: String,
    pub size: u64,
}

/// What `pacman -Sp` prints for [`parse_incoming`]: name, the version the
/// transaction brings (from the sync databases), size and location.
pub const INCOMING_FORMAT: &str = "%n %v %s %l";

/// What `pacman -Sp --print-format` [`INCOMING_FORMAT`] prints, taken
/// apart: one package a line, its name, version, size in bytes and
/// location (the file's name is the location's last part). Lines that are
/// not that are skipped.
#[must_use]
pub fn parse_incoming(text: &str) -> Vec<Incoming> {
    text.lines()
        .filter_map(|l| {
            let mut p = l.split_whitespace();
            let (name, version, size, loc) = (p.next()?, p.next()?, p.next()?, p.next()?);
            if p.next().is_some() {
                return None;
            }
            let size = size.parse().ok()?;
            let file = loc.rsplit('/').next()?.to_owned();
            (!file.is_empty()).then(|| Incoming {
                name: name.to_owned(),
                version: version.to_owned(),
                from: String::new(),
                file,
                size,
            })
        })
        .collect()
}

/// Give each of `list` the version installed now, from what `pacman -Q`
/// prints (`name version` a line, the local database, ADR 0369); a package
/// not installed keeps "". Lines that are not that are skipped.
pub fn with_installed(list: &mut [Incoming], installed: &str) {
    let local: std::collections::HashMap<&str, &str> = installed
        .lines()
        .filter_map(|l| {
            let mut p = l.split_whitespace();
            let (name, version) = (p.next()?, p.next()?);
            p.next().is_none().then_some((name, version))
        })
        .collect();
    for i in list {
        if let Some(v) = local.get(i.name.as_str()) {
            (*v).clone_into(&mut i.from);
        }
    }
}

/// How much of each of `incoming` is downloaded into `caches`, in its
/// order: a file in a cache counts whole; one still coming counts what
/// pacman has written of it, in its `download-*` directory as `FILE.part`
/// (never more than the file's size).
#[must_use]
pub fn downloaded_each(incoming: &[Incoming], caches: &[PathBuf]) -> Vec<u64> {
    let parts: Vec<PathBuf> = caches
        .iter()
        .filter_map(|c| std::fs::read_dir(c).ok())
        .flatten()
        .flatten()
        .map(|e| e.path())
        .filter(|p| {
            p.is_dir()
                && p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.starts_with("download-"))
        })
        .collect();
    incoming
        .iter()
        .map(|i| {
            if caches.iter().any(|c| c.join(&i.file).is_file()) {
                return i.size;
            }
            let part = format!("{}.part", i.file);
            parts
                .iter()
                .find_map(|d| std::fs::metadata(d.join(&part)).ok())
                .map_or(0, |m| m.len().min(i.size))
        })
        .collect()
}

/// How much of `incoming` is downloaded into `caches`, all together.
#[must_use]
pub fn downloaded(incoming: &[Incoming], caches: &[PathBuf]) -> u64 {
    downloaded_each(incoming, caches).iter().sum()
}

/// A package pacman finished, from one line of its log: `[ALPM] upgraded
/// NAME (...)`, and the same for installed, removed, downgraded and
/// reinstalled. Any other line is not one.
#[must_use]
pub fn alpm_done(line: &str) -> Option<&str> {
    let rest = line.split("[ALPM] ").nth(1)?;
    let mut words = rest.split_whitespace();
    let verb = words.next()?;
    if !matches!(
        verb,
        "upgraded" | "installed" | "removed" | "downgraded" | "reinstalled"
    ) {
        return None;
    }
    words.next()
}

/// What `path` holds from byte `from` on; `None` when there is nothing
/// new or it cannot be read.
fn read_from(path: &Path, from: u64) -> Option<Vec<u8>> {
    use std::io::{Read as _, Seek as _, SeekFrom};
    let mut f = std::fs::File::open(path).ok()?;
    if f.metadata().ok()?.len() <= from {
        return None;
    }
    f.seek(SeekFrom::Start(from)).ok()?;
    let mut buf = Vec::new();
    f.read_to_end(&mut buf).ok()?;
    Some(buf)
}

/// The whole lines at the start of `text`, read from a log: how many bytes
/// they take, and what they say. The cut is found on the bytes, never on
/// the decoded text (review on #397): a scriptlet's line in another
/// encoding decodes longer, and the offset must stay a true file position.
fn whole_lines(text: &[u8]) -> Option<(usize, String)> {
    let end = text.iter().rposition(|&b| b == b'\n')?;
    Some((end + 1, String::from_utf8_lossy(&text[..end]).into_owned()))
}

/// A watch on one step, from a thread of its own; it stops (and its last
/// reading is said) when dropped.
#[derive(Debug)]
pub struct Watch {
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Drop for Watch {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(t) = self.thread.take() {
            let _ = t.join();
        }
    }
}

/// How often a watch looks.
const EVERY: Duration = Duration::from_millis(250);

fn spawn(mut look: impl FnMut() + Send + 'static) -> Watch {
    let stop = Arc::new(AtomicBool::new(false));
    let seen = Arc::clone(&stop);
    let thread = std::thread::spawn(move || {
        while !seen.load(Ordering::SeqCst) {
            look();
            std::thread::sleep(EVERY);
        }
        look();
    });
    Watch {
        stop,
        thread: Some(thread),
    }
}

/// Watch the download of `incoming` into `caches`; `None` when progress
/// is off or nothing is to come.
#[must_use]
pub fn watch_download(incoming: Vec<Incoming>, caches: Vec<PathBuf>) -> Option<Watch> {
    let total: u64 = incoming.iter().map(|i| i.size).sum();
    if !enabled() || incoming.is_empty() {
        return None;
    }
    step(&Step::Queue(incoming.clone()));
    let mut last: Vec<Option<u64>> = vec![None; incoming.len()];
    let mut rate = Rate::new(RATE_WINDOW);
    let mut speed = 0;
    Some(spawn(move || {
        let each = downloaded_each(&incoming, &caches);
        let done: u64 = each.iter().sum();
        let now = rate.push(Instant::now(), done);
        // A stall is said too: the speed falls while no file moves.
        let stalled = now != speed;
        speed = now;
        let files: Vec<(String, u64)> = incoming
            .iter()
            .zip(&each)
            .zip(&mut last)
            .filter_map(|((i, &now), seen)| {
                (*seen != Some(now)).then(|| {
                    *seen = Some(now);
                    (i.name.clone(), now)
                })
            })
            .collect();
        if !files.is_empty() || stalled {
            step(&Step::Download {
                done,
                total,
                speed,
                files,
            });
        }
    }))
}

/// pacman's log read a line at a time into install lines (ADR 0338, 0368):
/// one for each package done, and one when the phase moves, at
/// `transaction started` (install) and at the first hook after it (hooks).
/// A phase line names the last package done, never none: a line naming no
/// package starts a new pass in the panel and clears its ticks; before the
/// first package there is nothing to clear.
#[derive(Debug)]
pub struct InstallReader {
    total: usize,
    done: usize,
    phase: Phase,
    last: String,
}

impl InstallReader {
    #[must_use]
    pub const fn new(total: usize) -> Self {
        Self {
            total,
            done: 0,
            phase: Phase::Verify,
            last: String::new(),
        }
    }

    /// The install line `line` of the log gives, if any.
    pub fn line(&mut self, line: &str) -> Option<Step> {
        if let Some(p) = alpm_done(line) {
            self.done += 1;
            self.phase = Phase::Install;
            p.clone_into(&mut self.last);
            return Some(self.step());
        }
        let next = log_phase(line)?;
        let moved = match next {
            // Each transaction start is said (another transaction in the
            // same watch goes back from its hooks to install).
            Phase::Install => true,
            // The hooks before the first change stay part of `verify`.
            Phase::Hooks => self.phase == Phase::Install,
            Phase::Verify => false,
        };
        if !moved {
            return None;
        }
        self.phase = next;
        Some(self.step())
    }

    fn step(&self) -> Step {
        Step::Install {
            done: self.done,
            total: self.total.max(self.done),
            package: self.last.clone(),
            phase: self.phase,
        }
    }
}

/// Watch pacman's log at `log` from where it ends now, for the packages
/// [`expect`]ed (more when more come); `None` when progress is off.
#[must_use]
pub fn watch_install(log: &Path) -> Option<Watch> {
    if !enabled() {
        return None;
    }
    let total = EXPECTED.load(Ordering::SeqCst);
    let log = log.to_path_buf();
    let mut from = std::fs::metadata(&log).map_or(0, |m| m.len());
    let mut reader = InstallReader::new(total);
    step(&Step::Targets(incoming()));
    step(&Step::Install {
        done: 0,
        total,
        package: String::new(),
        phase: Phase::Verify,
    });
    Some(spawn(move || {
        // Only what was written since the last look, never the whole log.
        let Some(text) = read_from(&log, from) else {
            return;
        };
        // Only whole lines: a line still being written waits.
        let Some((used, new)) = whole_lines(&text) else {
            return;
        };
        // Each package its own line, so the window ticks every one off.
        for l in new.lines() {
            if let Some(next) = reader.line(l) {
                if let Some(p) = alpm_done(l)
                    && let Ok(mut t) = TOUCHED.lock()
                {
                    t.push(p.to_owned());
                }
                step(&next);
            }
        }
        from += u64::try_from(used).unwrap_or(0);
    }))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir cannot be made"
    )]
    use super::*;

    #[test]
    fn a_log_line_in_another_encoding_keeps_the_offset_true() {
        // Review on #397: Latin-1 from a scriptlet, then a package line.
        let mut log = b"[ALPM-SCRIPTLET] caf\xe9 \xe9t\xe9\n".to_vec();
        log.extend_from_slice(b"[ALPM] upgraded firefox (1 -> 2)\npartial");
        let (used, text) = whole_lines(&log).expect("whole lines");
        assert_eq!(used, log.len() - b"partial".len());
        assert!(text.ends_with("[ALPM] upgraded firefox (1 -> 2)"));
        assert!(whole_lines(b"no end yet").is_none());
    }

    #[test]
    fn a_retry_counts_only_what_it_installs() {
        // Review on #397: linux and its headers held back, firefox left.
        expect(vec![
            "linux".into(),
            "linux-headers".into(),
            "firefox".into(),
        ]);
        assert_eq!(expected(), 3);
        hold_back("linux,linux-headers");
        assert_eq!(expected(), 1);
        assert_eq!(incoming(), vec!["firefox".to_owned()]);
    }

    #[test]
    fn a_step_is_one_line_of_json() {
        assert_eq!(Step::Sync.json(), r#"{"step":"sync"}"#);
        let d: serde_json::Value = serde_json::from_str(
            &Step::Download {
                done: 5,
                total: 9,
                speed: 2,
                files: vec![("mesa".into(), 5)],
            }
            .json(),
        )
        .expect("json");
        assert_eq!(d["step"], "download");
        assert_eq!(d["done"], 5);
        assert_eq!(d["total"], 9);
        assert_eq!(d["files"]["mesa"], 5);
        let q: serde_json::Value = serde_json::from_str(
            &Step::Queue(vec![
                Incoming {
                    name: "a".into(),
                    version: "2-1".into(),
                    from: "1-1".into(),
                    file: "a.pkg".into(),
                    size: 3,
                },
                Incoming {
                    name: "b".into(),
                    version: "1:4.0-1".into(),
                    from: String::new(),
                    file: "b.pkg".into(),
                    size: 4,
                },
            ])
            .json(),
        )
        .expect("json");
        assert_eq!(q["step"], "queue");
        assert_eq!(q["packages"][1]["name"], "b");
        assert_eq!(q["packages"][1]["size"], 4);
        // ADR 0369: each package's versions, the installed one ("" for a
        // package not there yet) and the one coming, for the window's rows.
        assert_eq!(q["packages"][0]["from"], "1-1");
        assert_eq!(q["packages"][0]["to"], "2-1");
        assert_eq!(q["packages"][1]["from"], "");
        assert_eq!(q["packages"][1]["to"], "1:4.0-1");
        // ADR 0369 (CodeRabbit on #428): the install pass names its own
        // targets, so a package held back is never lit as installing.
        let t: serde_json::Value =
            serde_json::from_str(&Step::Targets(vec!["firefox".into()]).json()).expect("json");
        assert_eq!(t["step"], "targets");
        assert_eq!(t["packages"][0], "firefox");
        let i: serde_json::Value = serde_json::from_str(
            &Step::Install {
                done: 2,
                total: 3,
                package: "mesa".into(),
                phase: Phase::Install,
            }
            .json(),
        )
        .expect("json");
        assert_eq!(i["package"], "mesa");
    }

    #[test]
    fn incoming_is_taken_from_pacman_print() {
        // ADR 0369: `%n %v %s %l`, the coming version second.
        assert_eq!(INCOMING_FORMAT, "%n %v %s %l");
        let got = parse_incoming(
            "mesa 1:25.3.0-2 23456 https://mirror/core/os/x86_64/mesa-1-1-x86_64.pkg.tar.zst\n\
             local 1-1 10 file:///var/cache/pacman/pkg/local-1-any.pkg.tar.zst\n\
             garbage\n\
             nosize 1-1 abc https://x/y\n\
             oldformat 23456 https://x/oldformat-1-1-any.pkg.tar.zst\n",
        );
        assert_eq!(
            got,
            vec![
                Incoming {
                    name: "mesa".into(),
                    version: "1:25.3.0-2".into(),
                    from: String::new(),
                    file: "mesa-1-1-x86_64.pkg.tar.zst".into(),
                    size: 23456
                },
                Incoming {
                    name: "local".into(),
                    version: "1-1".into(),
                    from: String::new(),
                    file: "local-1-any.pkg.tar.zst".into(),
                    size: 10
                },
            ]
        );
    }

    #[test]
    fn each_incoming_package_gets_its_installed_version() {
        // ADR 0369: the installed version from `pacman -Q` (the local
        // database); a package not installed keeps "".
        let mut list = parse_incoming(
            "linux 6.18.3.arch1-1 100 https://m/linux.pkg\n\
             newdep 2-1 5 https://m/newdep.pkg\n",
        );
        with_installed(
            &mut list,
            "glibc 2.42-1\nlinux 6.18.2.arch1-1\nbroken line here\n",
        );
        assert_eq!(list[0].from, "6.18.2.arch1-1");
        assert_eq!(list[0].version, "6.18.3.arch1-1");
        assert_eq!(list[1].from, "");
    }

    #[test]
    fn downloaded_counts_whole_files_and_parts() {
        let t = std::env::temp_dir().join(format!("simurvan-progress-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&t);
        std::fs::create_dir_all(t.join("download-abc")).expect("dir");
        std::fs::write(t.join("a.pkg"), vec![0; 3]).expect("a");
        std::fs::write(t.join("download-abc/b.pkg.part"), vec![0; 40]).expect("b");
        let inc = vec![
            Incoming {
                name: "a".into(),
                file: "a.pkg".into(),
                size: 100,
                ..Incoming::default()
            },
            Incoming {
                name: "b".into(),
                file: "b.pkg".into(),
                size: 30,
                ..Incoming::default()
            },
            Incoming {
                name: "c".into(),
                file: "c.pkg".into(),
                size: 7,
                ..Incoming::default()
            },
        ];
        // a: whole (its size, not what is on disk); b: its part, never past
        // its size; c: nothing yet.
        assert_eq!(downloaded(&inc, std::slice::from_ref(&t)), 130);
        assert_eq!(
            downloaded_each(&inc, std::slice::from_ref(&t)),
            vec![100, 30, 0]
        );
        let _ = std::fs::remove_dir_all(&t);
    }

    #[test]
    fn a_restart_only_for_what_needs_one() {
        let t = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        assert_eq!(reboot_reason(true, &[]), Some("kernel"));
        assert_eq!(reboot_reason(false, &t(&["amd-ucode"])), Some("microcode"));
        assert_eq!(
            reboot_reason(false, &t(&["intel-ucode"])),
            Some("microcode")
        );
        assert_eq!(
            reboot_reason(false, &t(&["mesa", "nvidia-utils"])),
            Some("graphics")
        );
        assert_eq!(
            reboot_reason(false, &t(&["nvidia-580xx-utils"])),
            Some("graphics")
        );
        // The desktop, the shell, systemd, Mesa and apps start new on their
        // own: no restart.
        assert_eq!(
            reboot_reason(
                false,
                &t(&["hyprland", "simurvan", "systemd", "mesa", "firefox"])
            ),
            None
        );
    }

    #[test]
    fn the_log_is_read_from_where_it_was() {
        let t = std::env::temp_dir().join(format!("simurvan-progress-log-{}", std::process::id()));
        std::fs::write(&t, "abcdef").expect("log");
        assert_eq!(read_from(&t, 2).as_deref(), Some(&b"cdef"[..]));
        assert_eq!(read_from(&t, 6), None);
        assert_eq!(read_from(&t.with_extension("none"), 0), None);
        let _ = std::fs::remove_file(&t);
    }

    #[test]
    fn a_finished_package_is_read_from_the_log() {
        assert_eq!(
            alpm_done("[2026-12-27T03:40:00+0330] [ALPM] upgraded mesa (1-1 -> 2-1)"),
            Some("mesa")
        );
        assert_eq!(
            alpm_done("[2026-12-27T03:40:00+0330] [ALPM] installed fzf (0.5-1)"),
            Some("fzf")
        );
        assert_eq!(
            alpm_done("[2026-12-27T03:40:00+0330] [ALPM] removed old (1-1)"),
            Some("old")
        );
        assert_eq!(
            alpm_done("[2026-12-27T03:40:00+0330] [ALPM] transaction started"),
            None
        );
        assert_eq!(
            alpm_done("[2026-12-27T03:40:00+0330] [PACMAN] upgraded x"),
            None
        );
    }

    #[test]
    fn the_download_says_its_speed_and_what_is_left() {
        // ADR 0368: the window shows how fast and how much is left.
        let d: serde_json::Value = serde_json::from_str(
            &Step::Download {
                done: 5,
                total: 9,
                speed: 2,
                files: vec![("mesa".into(), 5)],
            }
            .json(),
        )
        .expect("json");
        assert_eq!(d["speed"], 2);
        assert_eq!(d["left"], 4);
    }

    #[test]
    fn the_speed_is_the_bytes_of_the_last_seconds() {
        let t0 = std::time::Instant::now();
        let s = |ms: u64| t0 + Duration::from_millis(ms);
        let mut r = Rate::new(Duration::from_secs(3));
        // One reading is no speed yet.
        assert_eq!(r.push(s(0), 0), 0);
        assert_eq!(r.push(s(1000), 1000), 1000);
        assert_eq!(r.push(s(2000), 3000), 1500);
        // What is older than the window no longer counts: from 1 s to 4 s,
        // 1000 to 7000 bytes.
        assert_eq!(r.push(s(4000), 7000), 2000);
        // A stall reads as it is: down to nothing once the window holds no
        // new bytes.
        assert_eq!(r.push(s(7500), 7000), 0);
        // A count that goes back (a retry from the archive starts its file
        // again) never reads as a negative or huge speed.
        assert_eq!(r.push(s(8000), 100), 0);
    }

    #[test]
    fn the_install_phase_is_read_from_the_log() {
        let at = "[Sun 2026-12-27 3:40 AM (UTC+03:30)] ";
        assert_eq!(
            log_phase(&format!("{at}[ALPM] transaction started")),
            Some(Phase::Install)
        );
        assert_eq!(
            log_phase(&format!(
                "{at}[ALPM] running '30-systemd-daemon-reload.hook'..."
            )),
            Some(Phase::Hooks)
        );
        assert_eq!(
            log_phase(&format!("{at}[ALPM] transaction completed")),
            Some(Phase::Hooks)
        );
        assert_eq!(
            log_phase(&format!("{at}[ALPM] upgraded mesa (1-1 -> 2-1)")),
            None
        );
        assert_eq!(log_phase(&format!("{at}[PACMAN] running 'x'")), None);
        let i: serde_json::Value = serde_json::from_str(
            &Step::Install {
                done: 0,
                total: 3,
                package: String::new(),
                phase: Phase::Verify,
            }
            .json(),
        )
        .expect("json");
        assert_eq!(i["phase"], "verify");
        assert_eq!(Phase::Hooks.word(), "hooks");
    }

    #[test]
    fn the_install_phase_is_said_when_the_transaction_starts() {
        // CodeRabbit on #426: `transaction started` moved to install with
        // no line, so the reader kept `verify` until the first package.
        let at = "[Sun 2026-12-27 3:40 AM (UTC+03:30)] [ALPM] ";
        let mut r = InstallReader::new(2);
        assert_eq!(r.line(&format!("{at}running '10-snap.hook'...")), None);
        assert_eq!(
            r.line(&format!("{at}transaction started")),
            Some(Step::Install {
                done: 0,
                total: 2,
                package: String::new(),
                phase: Phase::Install
            })
        );
        assert_eq!(
            r.line(&format!("{at}upgraded mesa (1-1 -> 2-1)")),
            Some(Step::Install {
                done: 1,
                total: 2,
                package: "mesa".into(),
                phase: Phase::Install
            })
        );
        // A second transaction in the same watch never names no package
        // (that starts a new pass in the panel, clearing its ticks).
        assert_eq!(
            r.line(&format!("{at}transaction started")),
            Some(Step::Install {
                done: 1,
                total: 2,
                package: "mesa".into(),
                phase: Phase::Install
            })
        );
        assert_eq!(
            r.line(&format!("{at}running '30-systemd-daemon-reload.hook'...")),
            Some(Step::Install {
                done: 1,
                total: 2,
                package: "mesa".into(),
                phase: Phase::Hooks
            })
        );
        // Said once: a second hook is the same phase.
        assert_eq!(r.line(&format!("{at}running '90-x.hook'...")), None);
        assert_eq!(r.line(&format!("{at}transaction completed")), None);
    }
}
