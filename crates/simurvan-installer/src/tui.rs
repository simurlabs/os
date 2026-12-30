//! The guided install on the Linux console (ADR 0022, 0023, 0024, 0069):
//! Welcome (the checks), Keyboard, This computer, Disk, How (whole disk or
//! next to what is there; encryption), You (name, user, password,
//! computer), Time zone, Summary (everything chosen, the disk before and
//! after, then "Are you sure?"), Installing; then Done. Every choice is
//! picked with the arrow keys and Enter; only names and passwords are
//! typed. Nothing is written before the summary's second confirmation.
//!
//! This file holds the state and the keys; `view` draws it, in the
//! palette of `theme`, which is set into the console's 16 slots for as
//! long as the installer runs.

mod canvas;
mod disk_map;
mod simurgh;
mod theme;
mod view;

pub use view::draw;

use crossterm::event::{self, Event as Ev, KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::Backend;
use simurvan_install_core::answers::{self, Answers, Install};
use simurvan_install_core::disks::{self, Disk};
use simurvan_install_core::hardware::{self, Report};
use simurvan_install_core::instance;
use simurvan_install_core::medium::{self, Signer, Verdict};
use simurvan_install_core::plan::Plan;
use simurvan_install_core::preflight::{self, Check};
use simurvan_install_core::regions::{self, Zone};
use simurvan_install_core::rescue;
use simurvan_install_core::steps::{self, Env, Event};
use simurvan_install_core::wifi;
use simurvan_system::Machine;
use std::collections::VecDeque;
use std::path::Path;
use std::sync::mpsc;
use std::time::{Duration, Instant};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Screen {
    Welcome,
    /// The keyboard, first: every later screen is typed with it, the
    /// passphrase and the password included (loaded at once).
    Keyboard,
    Disk,
    How,
    You,
    Region,
    /// Everything chosen, then "Are you sure?" (ADR 0069).
    Summary,
    Installing,
    Done,
    /// Repair an installed Simurvan (ADR 0027 D): from *Welcome*, R.
    Rescue,
    /// Join a Wi-Fi network: from *Welcome*, W.
    Wifi,
}

/// What *Wi-Fi* runs between two frames.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum WAction {
    Scan,
    Connect,
}

/// The Wi-Fi screen's state.
#[derive(Debug, Clone, Default)]
pub struct WifiState {
    pub station: Option<String>,
    pub nets: Vec<wifi::Net>,
    pub sel: usize,
    /// Typing the passphrase of the selected network.
    pub typing: Option<String>,
    pub pending: Option<WAction>,
    /// The last join that worked.
    pub joined: Option<String>,
}

/// Where the repair is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RStage {
    /// Which installed system (when there are several).
    Pick,
    /// Its passphrase or recovery key.
    Unlock,
    /// What to do with it.
    Menu,
    /// Which snapshot to go back to.
    Snapshots,
    /// What the last job printed.
    Result,
}

/// What the event loop runs for the repair, between two frames.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RAction {
    Find,
    Open,
    List,
    Run(rescue::Job),
    Close,
}

/// The menu of an opened system, in order.
const RESCUE_MENU: [&str; 6] = [
    "Back to the system as installed (your files in /home stay)",
    "Back to an earlier snapshot",
    "Repair the boot loader (Limine and its menu)",
    "Check the system (simurvan doctor)",
    "Open a shell, with the system mounted at /mnt",
    "Close it and go back",
];

/// The repair's state.
#[derive(Debug, Clone)]
pub struct Rescue {
    pub found: Vec<rescue::Found>,
    pub sel: usize,
    pub stage: RStage,
    pub secret: String,
    pub menu: usize,
    pub snaps: Vec<(u32, String)>,
    pub snap: usize,
    pub out: Vec<String>,
    /// A change asked for once: Enter again does it.
    pub armed: Option<rescue::Job>,
    pub pending: Option<RAction>,
    /// The system is mounted at /mnt.
    pub opened: bool,
    pub shell: bool,
}

impl Rescue {
    fn new() -> Self {
        Self {
            found: Vec::new(),
            sel: 0,
            stage: RStage::Pick,
            secret: String::new(),
            menu: 0,
            snaps: Vec::new(),
            snap: 0,
            out: Vec::new(),
            armed: None,
            pending: Some(RAction::Find),
            opened: false,
            shell: false,
        }
    }
}

/// `text` as a QR code in half blocks, two modules a cell, with the
/// standard quiet zone of 4: light modules are drawn (the console is dark), so a phone
/// reads dark on light. Empty when it does not fit a QR code.
fn qr_rows(text: &str) -> Vec<String> {
    let Ok(code) = qrcode::QrCode::with_error_correction_level(text, qrcode::EcLevel::M) else {
        return Vec::new();
    };
    let w = code.width();
    let colors = code.to_colors();
    let quiet = 4;
    let n = w + 2 * quiet;
    let light = |x: usize, y: usize| {
        x < quiet
            || y < quiet
            || x >= w + quiet
            || y >= w + quiet
            || colors[(y - quiet) * w + (x - quiet)] == qrcode::Color::Light
    };
    (0..n)
        .step_by(2)
        .map(|y| {
            (0..n)
                .map(|x| match (light(x, y), y + 1 < n && light(x, y + 1)) {
                    (true, true) => '\u{2588}',
                    (true, false) => '\u{2580}',
                    (false, true) => '\u{2584}',
                    (false, false) => ' ',
                })
                .collect()
        })
        .collect()
}

/// Passwords shorter than this are warned about once.
const SHORT_PASSWORD: usize = 8;

fn hash_of(s: &str) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut h = std::collections::hash_map::DefaultHasher::new();
    s.hash(&mut h);
    h.finish()
}

/// What is typed on *You* (ADR 0024 decision 1: typing only for these).
const YOU: [&str; 5] = [
    "Your name",
    "User name",
    "Password",
    "Password again",
    "Computer name",
];

/// Frames of the Simurgh's three wing beats on *Done* after a finished
/// install (ADR 0085), at [`FLAP_FRAME`] each.
const ANIM_FRAMES: usize = simurgh::FLAP_FRAMES;
/// Frames of its landing on *Done* after a stopped one (ADR 0084).
const LAND_FRAMES: usize = simurgh::LAND_FRAMES;
/// Frames after the flap, the bird at rest: the light runs through it and
/// *Done*'s words come in (ADR 0085), at [`FLAP_FRAME`] each.
const SETTLE_FRAMES: usize = view::WORDS_FRAMES;
/// Frames since a screen came are counted up to here (enough for every
/// arrival on it).
const SINCE_MAX: usize = 600;
const _: () = assert!(SINCE_MAX >= view::WELCOME_FRAMES, "Welcome arrives in full");
/// One frame of anything that moves: the animations, the Simurgh's light,
/// a screen fading in. Keys are read between frames, never after them.
const FRAME: Duration = Duration::from_millis(60);
/// One frame of the flap and what follows it, 30 a second (ADR 0085).
const FLAP_FRAME: Duration = Duration::from_millis(33);
/// Frames a new screen takes to fade in.
const FADE_FRAMES: usize = 2;

/// The steps of *How*: the way onto the disk, encryption, the passphrase.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HowStep {
    Way,
    Encrypt,
    Passphrase,
}

/// A list filtered by what is typed: `sel` is a position in `shown`.
#[derive(Debug, Clone, Default)]
pub struct Picker {
    pub query: String,
    pub shown: Vec<usize>,
    pub sel: usize,
}

impl Picker {
    fn nav(&mut self, k: KeyCode) -> bool {
        let last = self.shown.len().saturating_sub(1);
        self.sel = match k {
            KeyCode::Up => self.sel.saturating_sub(1),
            KeyCode::Down => (self.sel + 1).min(last),
            KeyCode::PageUp => self.sel.saturating_sub(10),
            KeyCode::PageDown => (self.sel + 10).min(last),
            KeyCode::Home => 0,
            KeyCode::End => last,
            _ => return false,
        };
        true
    }
    fn current(&self) -> Option<usize> {
        self.shown.get(self.sel).copied()
    }
}

/// Up and down through `n` choices.
fn step_choice(sel: usize, n: usize, k: KeyCode) -> usize {
    match k {
        KeyCode::Up | KeyCode::Home => sel.saturating_sub(if k == KeyCode::Home { sel } else { 1 }),
        KeyCode::Down | KeyCode::End => {
            if k == KeyCode::End {
                n.saturating_sub(1)
            } else {
                (sel + 1).min(n.saturating_sub(1))
            }
        }
        _ => sel,
    }
}

/// Everything the screens show; no terminal in here, so it is tested with
/// ratatui's test backend.
#[derive(Debug)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "independent switches of the screens, each read on its own"
)]
pub struct App {
    pub screen: Screen,
    pub checks: Vec<Check>,
    pub disks: Vec<Disk>,
    pub disk: usize,
    /// The ways the chosen disk offers: free space first when it has room.
    pub ways: Vec<Install>,
    pub way: usize,
    pub how: HowStep,
    /// 0 no, 1 yes.
    pub encrypt: usize,
    pub pass: [String; 2],
    pub pass_field: usize,
    pub you: [String; 5],
    pub you_field: usize,
    /// The computer's model (DMI) for the suggested host name.
    pub model: String,
    /// The host name last suggested: while the field still holds it, it
    /// follows the user name; once typed, it stays.
    pub host_suggested: String,
    /// A short password the person kept after the warning (its hash, not
    /// the password).
    pub short_ok: Option<u64>,
    /// The encrypted install's recovery key, shown once on *Done*.
    pub recovery: Option<String>,
    /// The recovery key's last group, typed back on *Done*.
    pub key_back: String,
    /// The repair of an installed system, while on *Rescue*.
    pub rescue: Option<Rescue>,
    /// Joining Wi-Fi, while on *Wi-Fi*.
    pub wifi: Option<WifiState>,
    /// Loads a console keymap now (`loadkeys`); tests and `--render` keep
    /// the default, which loads nothing.
    pub loadkeys: fn(&str) -> Result<(), String>,
    /// Reads the machine's power when the install is confirmed (tests
    /// replace it).
    pub power: fn() -> Option<hardware::Power>,
    /// Reads the machine's disks again when the install is confirmed
    /// (audit IC-1; tests replace it).
    pub disks_now: fn() -> Result<Vec<Disk>, String>,
    /// The live system's root, `/`: the answers are checked against its
    /// time zones and users when the install is confirmed (audit IC-5;
    /// tests replace it).
    pub live: std::path::PathBuf,
    /// The hardware clock's offset from UTC, when known (tests replace it).
    pub rtc_offset: fn() -> Option<i64>,
    /// The keymap last loaded on this console.
    pub loaded: Option<String>,
    pub zones: Vec<Zone>,
    pub zone: Picker,
    pub maps: Vec<String>,
    pub map: Picker,
    pub error: Option<String>,
    /// The summary's plan, as drawn: only it is confirmed (ADR 0069).
    pub plan: Option<Plan>,
    /// The summary's focused button: 0 change something, 1 install.
    pub focus: usize,
    /// "Are you sure?" over the summary, and its focused button: 0 go
    /// back, 1 erase and install.
    pub sure: Option<usize>,
    /// Frames since the screen changed, while it fades in.
    pub fade: usize,
    /// Frames since the screen changed (up to [`SINCE_MAX`]): the birds of
    /// a step fly in, the thread reaches it, its heading is typed in.
    pub since: usize,
    /// The screen before this one, for what this one adds (ADR 0084).
    pub came_from: Screen,
    /// Welcome's details, opened with D (or by Enter held back): why the
    /// computer is not ready, or what the USB stick's check found
    /// (ADR 0177).
    pub why: bool,
    /// Started with a screen reader (`accessibility=` on the kernel's
    /// command line): nothing moves, and Welcome says its quiet keys
    /// aloud too (ADR 0177).
    pub speech: bool,
    /// A stopped install's details put away with D.
    pub hide_log: bool,
    /// The terminal shows true colour: the palette is drawn as RGB.
    pub rgb: bool,
    pub step: Option<usize>,
    pub done_steps: usize,
    pub notes: Vec<String>,
    pub outcome: Option<Result<(), String>>,
    /// After a finished install: the new system written out and its disk
    /// let go of (sync, unmount, the encrypted root closed), before *Done*
    /// asks for the USB stick to be removed: the live system runs from
    /// the stick, so it must not go while the disk is still in use.
    pub closed: Option<Result<(), String>>,
    /// The installer lock (audit RX-IN-1), held from the start until the
    /// install has finished and let go of its disk ([`App::lets_go_of_the_lock`]).
    pub lock: Option<instance::Held>,
    /// Frames of the *Done* animation drawn so far.
    pub anim: usize,
    pub tick: usize,
    pub quit: bool,
    /// Enter on a finished *Done* restarts the machine (not with
    /// `--no-reboot`, which only returns to the shell).
    pub reboot: bool,
    /// The boot medium's check (ADR 0025), as the service last wrote it.
    pub medium: Verdict,
    /// An install confirmed while the medium was still being checked: it
    /// begins on a good verdict and is dropped on any other.
    pub pending: Option<simurvan_install_core::plan::Confirmed>,
    /// The plan the running (or stopped) install took: a stopped install
    /// runs it again on R, without asking every question again.
    pub ran: Option<simurvan_install_core::plan::Confirmed>,
    /// The hardware report (ADR 0025 decision 3).
    pub hardware: Report,
    /// What this computer gets from the hardware table, and why (ADR 0042
    /// H2a): one line per row, written to the install log as it begins
    /// (ADR 0084: no screen of its own).
    pub hardware_plan: Vec<String>,
    /// *Installing*: Enter shows and hides what each step is doing, line
    /// by line (the commands, what they print, every file written).
    pub details: bool,
    /// The last [`LOG_KEEP`] lines of that.
    pub log: VecDeque<String>,
    /// Files the current step has written (the lines that are paths), and
    /// every detail it sent, its commands too.
    pub step_files: usize,
    pub step_seen: usize,
    /// When the install, and the current step, began; how long each
    /// finished step took, in seconds.
    pub began: Option<Instant>,
    pub step_began: Option<Instant>,
    /// Seconds the whole install took, from its first step to its end.
    pub finished_in: Option<u64>,
    /// The medium carries the system image (an offline install): which
    /// step takes the time, for the bar and the time left.
    pub source: Source,
    /// How far the current step is, done of total, when it says.
    pub part: Option<(u64, u64)>,
    pub took: Vec<Option<u64>>,
}

/// Lines the details view keeps.
const LOG_KEEP: usize = 400;

impl App {
    pub fn new(checks: Vec<Check>, disks: Vec<Disk>) -> Self {
        let first = disks.iter().position(Disk::installable).unwrap_or(0);
        let mut a = Self {
            screen: Screen::Welcome,
            checks,
            disks,
            disk: first,
            ways: Vec::new(),
            way: 0,
            how: HowStep::Way,
            // Encrypted unless the person says no (ADR 0027 E).
            encrypt: 1,
            pass: [String::new(), String::new()],
            pass_field: 0,
            you: [
                String::new(),
                String::new(),
                String::new(),
                String::new(),
                "simurvan".into(),
            ],
            you_field: 0,
            model: String::new(),
            host_suggested: "simurvan".into(),
            short_ok: None,
            recovery: None,
            key_back: String::new(),
            rescue: None,
            wifi: None,
            loadkeys: |_| Ok(()),
            power: || hardware::power(Path::new("/")),
            disks_now,
            live: std::path::PathBuf::from("/"),
            rtc_offset: || regions::rtc_offset(Path::new("/")),
            loaded: None,
            closed: None,
            lock: None,
            zones: Vec::new(),
            zone: Picker::default(),
            maps: Vec::new(),
            map: Picker::default(),
            error: None,
            plan: None,
            focus: 0,
            sure: None,
            fade: FADE_FRAMES,
            since: SINCE_MAX,
            came_from: Screen::Welcome,
            why: false,
            speech: false,
            hide_log: false,
            rgb: false,
            step: None,
            done_steps: 0,
            notes: Vec::new(),
            outcome: None,
            anim: 0,
            tick: 0,
            quit: false,
            reboot: true,
            medium: Verdict::Checking { done: 0, total: 0 },
            pending: None,
            ran: None,
            hardware: Report::default(),
            hardware_plan: Vec::new(),
            details: false,
            log: VecDeque::new(),
            step_files: 0,
            step_seen: 0,
            began: None,
            step_began: None,
            finished_in: None,
            source: Source::Image,
            part: None,
            took: vec![None; steps::STEPS.len()],
        };
        // The live system's lists are read by `run` (`load_zones`,
        // `load_keyboards`), where a list that cannot be read is a failed
        // check; tests give their own.
        a.set_regions(Vec::new(), Vec::new());
        a
    }

    /// A failed check on *Welcome*: the install cannot start while one is
    /// shown.
    fn fail_check(&mut self, name: &'static str, detail: String) {
        self.checks.push(Check {
            name,
            ok: false,
            detail,
        });
    }

    /// The regions offered, from `zoneinfo` (its `zone1970.tab` and the
    /// zones it names). When it gives no zone but UTC (the table missing
    /// or unreadable, or naming no zone that exists) that is a failed check
    /// naming the table (audit IL-12), not a list of UTC alone that would
    /// install every machine on UTC without a word.
    fn load_zones(&mut self, zoneinfo: &Path) {
        let zones = regions::zones(zoneinfo);
        if zones.len() > 1 {
            let maps = std::mem::take(&mut self.maps);
            self.set_regions(zones, maps);
            return;
        }
        let tab = zoneinfo.join("zone1970.tab");
        let why = match std::fs::File::open(&tab) {
            Err(e) => format!("{} cannot be read ({e})", tab.display()),
            Ok(_) => format!("{} names no time zone that exists", tab.display()),
        };
        self.fail_check(
            "time zones",
            format!("{why}, so no time zone can be offered"),
        );
    }

    /// The keyboards offered: the console keymaps under `keymaps` that the
    /// login screen and desktop have too, by the `table` (kbd-model-map).
    /// A table that cannot be read, or no keymap left, is a failed check on
    /// *Welcome* naming the file (audit IL-12), not a list cut down to US
    /// English that the install then refuses as "no graphical layout".
    fn load_keyboards(&mut self, table: &Path, keymaps: &Path) {
        let t = match std::fs::read_to_string(table) {
            Ok(t) => t,
            Err(e) => {
                self.fail_check(
                    "keyboards",
                    format!(
                        "{} cannot be read ({e}), so no keyboard can be offered",
                        table.display()
                    ),
                );
                return;
            }
        };
        let maps = regions::with_xkb(regions::keymaps(keymaps), &t);
        if maps.is_empty() {
            self.fail_check(
                "keyboards",
                format!(
                    "no console keymap under {} has a layout in {}, so no keyboard can be offered",
                    keymaps.display(),
                    table.display()
                ),
            );
            return;
        }
        let zones = std::mem::take(&mut self.zones);
        self.set_regions(zones, maps);
    }

    /// The region and keyboard lists (tests give their own).
    pub fn set_regions(&mut self, zones: Vec<Zone>, mut maps: Vec<String>) {
        if maps.is_empty() {
            maps.push("us".into());
        }
        self.zones = zones;
        self.maps = maps;
        self.zone = Picker {
            query: String::new(),
            shown: regions::filter(&self.zones, ""),
            sel: 0,
        };
        self.map = Picker {
            query: String::new(),
            shown: regions::filter_keymaps(&self.maps, ""),
            sel: 0,
        };
    }

    /// Entering *Region* with nothing searched: the zone the keyboard's
    /// country means is selected (offline, nothing asked of the network);
    /// typing searches as before.
    fn guess_zone(&mut self) {
        // Only while nothing was chosen: a zone picked by hand (the list
        // moved off UTC, its first row) stays when the person comes back.
        if !self.zone.query.is_empty() || self.zone.sel != 0 {
            return;
        }
        // The keyboard's country first; else a hardware clock kept in local
        // time (a machine that dual boots) once the clock is synced.
        let Some(name) = regions::guess_zone(&self.keymap())
            .or_else(|| (self.rtc_offset)().and_then(regions::guess_zone_from_offset))
        else {
            return;
        };
        if let Some(pos) = self
            .zone
            .shown
            .iter()
            .position(|&i| self.zones.get(i).is_some_and(|z| z.zone == name))
        {
            self.zone.sel = pos;
        }
    }

    fn timezone(&self) -> String {
        self.zone
            .current()
            .and_then(|i| self.zones.get(i))
            .map_or_else(|| "UTC".into(), |z| z.zone.clone())
    }

    fn keymap(&self) -> String {
        self.map
            .current()
            .and_then(|i| self.maps.get(i))
            .cloned()
            .unwrap_or_else(|| "us".into())
    }

    fn answers(&self) -> Answers {
        Answers {
            disk: self
                .disks
                .get(self.disk)
                .map(|d| d.path.clone())
                .unwrap_or_default(),
            install: self.ways.get(self.way).copied().unwrap_or_default(),
            encrypt: self.encrypt == 1,
            passphrase: if self.encrypt == 1 {
                self.pass[0].clone()
            } else {
                String::new()
            },
            fullname: self.you[0].trim().to_owned(),
            username: self.you[1].clone(),
            password: self.you[2].clone(),
            hostname: self.you[4].clone(),
            timezone: self.timezone(),
            keymap: self.keymap(),
            erase: String::new(),
        }
    }

    fn check_you(&self, i: usize) -> Result<(), String> {
        let v = &self.you[i];
        match i {
            0 => answers::check_fullname(v),
            // The live system's accounts, from the same root the confirmed
            // install is checked against (`live`, `/` on the ISO), never
            // the machine the installer happens to run on.
            1 => answers::check_username_free(
                v,
                &std::fs::read_to_string(self.live.join("etc/passwd")).unwrap_or_default(),
                &std::fs::read_to_string(self.live.join("etc/group")).unwrap_or_default(),
            ),
            2 => answers::check_password(v),
            3 if *v != self.you[2] => Err("the two passwords differ".into()),
            4 => answers::check_hostname(v),
            _ => Ok(()),
        }
    }

    fn check_pass(&self, i: usize) -> Result<(), String> {
        match i {
            0 => answers::check_passphrase(&self.pass[0]),
            _ if self.pass[1] != self.pass[0] => Err("the two passphrases differ".into()),
            _ => Ok(()),
        }
    }

    /// The medium's verdict changed (or not). Returns the install to start
    /// when one was waiting for it and the verdict is good; a waiting
    /// install is dropped, with the reason, on any other final verdict.
    pub fn set_medium(&mut self, v: Verdict) -> Option<simurvan_install_core::plan::Confirmed> {
        self.medium = v;
        if self.pending.is_none() || !self.medium.is_final() {
            return None;
        }
        let c = self.pending.take();
        if self.medium.allows_install() {
            self.screen = Screen::Installing;
            self.error = None;
            c
        } else {
            self.error = Some(self.medium.summary());
            None
        }
    }

    /// Welcome's keys (ADR 0177): Enter goes on, unless the computer is
    /// not ready, which opens the details instead; D opens and closes
    /// them; W, R and Esc are not shown but work as they always have.
    fn welcome_key(&mut self, code: KeyCode) {
        match code {
            // A stop in the hardware report (ADR 0025 decision 3), or a
            // check that failed, holds the install back here (ADR 0084).
            KeyCode::Enter if !self.checks.iter().all(|c| c.ok) => {
                self.why = true;
                self.error = Some("Simurvan cannot be installed on this computer yet".into());
            }
            KeyCode::Enter => match self.hardware.blockers().first() {
                None => {
                    self.screen = Screen::Keyboard;
                    self.why = false;
                    self.error = None;
                }
                Some(i) => {
                    self.why = true;
                    self.error = Some(format!("{} stops the install: {}", i.what, i.todo));
                }
            },
            KeyCode::Char('d' | 'D') => self.why = !self.why,
            KeyCode::Esc => self.quit = true,
            KeyCode::Char('w' | 'W') => {
                self.screen = Screen::Wifi;
                self.wifi = Some(WifiState {
                    pending: Some(WAction::Scan),
                    ..WifiState::default()
                });
                self.error = None;
            }
            KeyCode::Char('r' | 'R') => {
                self.screen = Screen::Rescue;
                self.rescue = Some(Rescue::new());
                self.error = None;
            }
            _ => {}
        }
    }

    /// Frames of *Done*'s animation: the three wing beats after a finished
    /// install (ADR 0085), the landing after a stopped one (ADR 0084).
    pub fn anim_len(&self) -> usize {
        if matches!(self.outcome, Some(Err(_))) {
            LAND_FRAMES
        } else {
            ANIM_FRAMES
        }
    }

    /// The *Done* animation is over (or skipped).
    pub fn anim_over(&self) -> bool {
        self.anim >= self.anim_len()
    }

    /// Frames after the animation until *Done* is settled: after a finished
    /// install, the light through the bird and the words coming in.
    fn settle_len(&self) -> usize {
        if self.outcome == Some(Ok(())) {
            SETTLE_FRAMES
        } else {
            0
        }
    }

    /// *Done* is as it stays: the animation and the words have come in.
    pub fn settled(&self) -> bool {
        self.anim >= self.anim_len() + self.settle_len()
    }

    /// Any key: straight to *Done* as it stays.
    fn skip_anim(&mut self) {
        self.anim = self.anim.max(self.anim_len() + self.settle_len());
    }

    /// The hardware report (ADR 0025). A keyboard that could not unlock
    /// an encrypted disk (ADR 0033) makes No the choice already selected
    /// on *How*, which says why.
    pub fn set_hardware(&mut self, report: Report) {
        if report.against_encryption().is_some() {
            self.encrypt = 0;
        }
        self.hardware = report;
    }

    /// Why *Disk* does not take `disk`, as it says it: by its name, never
    /// its device path ([`refusal`]).
    fn disk_refusal(&self, disk: &Disk) -> Option<String> {
        refusal(disk, &self.hardware)
            .map(|r| format!("{} cannot be used: {}", disk_map::title(disk), r.words()))
    }

    fn enter_how(&mut self) {
        let d = &self.disks[self.disk];
        self.ways = if d.free_space().is_ok() {
            vec![Install::Free, Install::Disk]
        } else {
            vec![Install::Disk]
        };
        self.way = 0;
        self.how = HowStep::Way;
        self.screen = Screen::How;
        self.error = None;
    }

    /// One key. Returns a confirmed plan when the user starts the install.
    #[allow(clippy::too_many_lines, reason = "one match arm per screen")]
    pub fn key(&mut self, k: KeyEvent) -> Option<simurvan_install_core::plan::Confirmed> {
        if k.kind != KeyEventKind::Press {
            return None;
        }
        if k.modifiers.contains(KeyModifiers::CONTROL) && k.code == KeyCode::Char('c') {
            match self.screen {
                // Never in the middle of writing a disk.
                Screen::Installing => {}
                // ADR 0027 decision 4 holds for Ctrl+C too: the key exists
                // only on this screen (and in RAM), so it is typed back first.
                Screen::Done if self.recovery_unconfirmed() => {
                    if self.settled() {
                        self.error = Some(TYPE_THE_KEY_BACK.into());
                    } else {
                        self.skip_anim();
                    }
                    return None;
                }
                _ => {
                    self.quit = true;
                    return None;
                }
            }
        }
        match self.screen {
            Screen::Welcome => {
                // Any key ends Welcome's arrival (ADR 0177), and still
                // does what it does.
                self.since = SINCE_MAX;
                self.welcome_key(k.code);
            }
            Screen::Rescue => self.rescue_key(k.code),
            Screen::Wifi => self.wifi_key(k.code),
            Screen::Keyboard => self.picker_key(k.code, false),
            Screen::Disk => match k.code {
                KeyCode::Up | KeyCode::Down | KeyCode::Home | KeyCode::End => {
                    self.disk = step_choice(self.disk, self.disks.len(), k.code);
                    self.error = None;
                }
                KeyCode::Enter => match self.disks.get(self.disk) {
                    Some(d) => match self.disk_refusal(d) {
                        Some(why) => self.error = Some(why),
                        None => self.enter_how(),
                    },
                    None => self.error = Some("no disk was found".into()),
                },
                KeyCode::Esc => {
                    self.screen = Screen::Keyboard;
                    self.error = None;
                }
                _ => {}
            },
            Screen::How => match (self.how, k.code) {
                (HowStep::Way, KeyCode::Up | KeyCode::Down | KeyCode::Home | KeyCode::End) => {
                    self.way = step_choice(self.way, self.ways.len(), k.code);
                }
                (HowStep::Way, KeyCode::Enter) => self.how = HowStep::Encrypt,
                (HowStep::Way, KeyCode::Esc) => {
                    self.screen = Screen::Disk;
                    self.error = None;
                }
                (HowStep::Encrypt, KeyCode::Up | KeyCode::Down | KeyCode::Home | KeyCode::End) => {
                    self.encrypt = step_choice(self.encrypt, 2, k.code);
                }
                (HowStep::Encrypt, KeyCode::Enter) if self.encrypt == 1 => {
                    self.how = HowStep::Passphrase;
                    self.pass_field = 0;
                }
                (HowStep::Encrypt, KeyCode::Enter) => {
                    self.screen = Screen::You;
                    self.error = None;
                }
                (HowStep::Encrypt, KeyCode::Esc) => self.how = HowStep::Way,
                (HowStep::Passphrase, KeyCode::Char(c)) => {
                    self.pass[self.pass_field].push(c);
                    self.error = None;
                }
                (HowStep::Passphrase, KeyCode::Backspace) => {
                    self.pass[self.pass_field].pop();
                }
                (HowStep::Passphrase, KeyCode::Up | KeyCode::BackTab) => self.pass_field = 0,
                (HowStep::Passphrase, KeyCode::Down | KeyCode::Tab) => self.pass_field = 1,
                (HowStep::Passphrase, KeyCode::Enter) => {
                    if let Err(e) = self.check_pass(self.pass_field) {
                        self.error = Some(format!("Passphrase: {e}"));
                    } else if self.pass_field == 0 {
                        self.pass_field = 1;
                    } else if let Err(e) = self.check_pass(0) {
                        self.pass_field = 0;
                        self.error = Some(format!("Passphrase: {e}"));
                    } else {
                        self.screen = Screen::You;
                        self.error = None;
                    }
                }
                (HowStep::Passphrase, KeyCode::Esc) => {
                    self.how = HowStep::Encrypt;
                    self.error = None;
                }
                _ => {}
            },
            Screen::You => match k.code {
                KeyCode::Char(c) => {
                    self.you[self.you_field].push(c);
                    self.error = None;
                }
                KeyCode::Backspace => {
                    self.you[self.you_field].pop();
                }
                KeyCode::Up | KeyCode::BackTab => self.you_field = self.you_field.saturating_sub(1),
                KeyCode::Down | KeyCode::Tab => {
                    self.you_field = (self.you_field + 1).min(YOU.len() - 1);
                }
                KeyCode::Enter => {
                    if let Err(e) = self.check_you(self.you_field) {
                        self.error = Some(format!("{}: {e}", YOU[self.you_field]));
                    } else if self.you_field == 2
                        && self.you[2].chars().count() < SHORT_PASSWORD
                        && self.short_ok != Some(hash_of(&self.you[2]))
                    {
                        // Short is allowed (it is their computer), but said
                        // once: a second Enter keeps it.
                        self.short_ok = Some(hash_of(&self.you[2]));
                        self.error = Some(format!(
                            "Password: under {SHORT_PASSWORD} characters is easy to guess. Enter again keeps it."
                        ));
                    } else {
                        // The user name follows the name until it is typed.
                        if self.you_field == 0 && self.you[1].is_empty() {
                            self.you[1] = answers::suggest_username(&self.you[0]);
                        }
                        // The host name follows the user name and the
                        // computer's model until it is typed.
                        if self.you_field <= 1 && self.you[4] == self.host_suggested {
                            self.host_suggested =
                                answers::suggest_hostname(&self.you[1], &self.model);
                            self.you[4].clone_from(&self.host_suggested);
                        }
                        if self.you_field + 1 < YOU.len() {
                            self.you_field += 1;
                        } else if let Some((i, e)) =
                            (0..YOU.len()).find_map(|i| self.check_you(i).err().map(|e| (i, e)))
                        {
                            self.you_field = i;
                            self.error = Some(format!("{}: {e}", YOU[i]));
                        } else {
                            self.screen = Screen::Region;
                            self.error = None;
                            self.guess_zone();
                        }
                    }
                }
                KeyCode::Esc => {
                    self.screen = Screen::How;
                    self.how = HowStep::Encrypt;
                    self.error = None;
                }
                _ => {}
            },
            Screen::Region => self.picker_key(k.code, true),
            Screen::Summary => return self.summary_key(k.code),
            Screen::Installing => {
                if k.code == KeyCode::Enter {
                    self.details = !self.details;
                }
            }
            Screen::Done
                if matches!(self.outcome, Some(Err(_)))
                    && matches!(k.code, KeyCode::Char('r' | 'R')) =>
            {
                return self.again();
            }
            Screen::Done
                if matches!(self.outcome, Some(Err(_)))
                    && matches!(k.code, KeyCode::Char('d' | 'D')) =>
            {
                self.anim = self.anim.max(self.anim_len());
                self.hide_log = !self.hide_log;
            }
            Screen::Done => {
                let last = self.recovery_last();
                if !self.settled() {
                    // Any key skips the animation.
                    self.skip_anim();
                } else if let Some(last) = last {
                    // ADR 0027 decision 4: its last group typed back, so
                    // nobody leaves without having written it down.
                    match k.code {
                        KeyCode::Char(c) if c.is_ascii_digit() && self.key_back.len() < 6 => {
                            self.key_back.push(c);
                            self.error = None;
                        }
                        KeyCode::Backspace => {
                            self.key_back.pop();
                        }
                        KeyCode::Enter | KeyCode::Esc if self.key_back == last => self.quit = true,
                        KeyCode::Enter | KeyCode::Esc => {
                            self.error = Some(TYPE_THE_KEY_BACK.into());
                        }
                        _ => {}
                    }
                } else if matches!(k.code, KeyCode::Enter | KeyCode::Esc) {
                    self.quit = true;
                }
            }
        }
        None
    }

    /// A key on *Summary* (ADR 0069). Its buttons and those of "Are you
    /// sure?" start on the way back, so a held or stray Enter never erases
    /// anything: the install starts only after two moves to the install
    /// button, each taken with Enter, and only for the plan shown.
    fn summary_key(&mut self, k: KeyCode) -> Option<simurvan_install_core::plan::Confirmed> {
        // Any key but Enter takes back an install waiting for the
        // medium's verdict.
        if self.pending.is_some() {
            if k != KeyCode::Enter {
                self.pending = None;
                self.error = None;
            }
            return None;
        }
        let other = |f: usize| 1 - f.min(1);
        match (self.sure, k) {
            (None, KeyCode::Left | KeyCode::Right | KeyCode::Tab | KeyCode::BackTab) => {
                self.focus = other(self.focus);
            }
            (None, KeyCode::Enter) if self.focus == 1 => {
                self.sure = Some(0);
                self.error = None;
            }
            (None, KeyCode::Enter | KeyCode::Esc) => {
                self.screen = Screen::Region;
                self.error = None;
            }
            (Some(f), KeyCode::Left | KeyCode::Right | KeyCode::Tab | KeyCode::BackTab) => {
                self.sure = Some(other(f));
            }
            (Some(1), KeyCode::Enter) => return self.confirm(),
            (Some(_), KeyCode::Enter | KeyCode::Esc) => {
                self.sure = None;
                self.error = None;
            }
            _ => {}
        }
        None
    }

    /// "Erase and install": the plan made again from the answers must be
    /// the one the summary showed; the battery and the stick are read now.
    fn confirm(&mut self) -> Option<simurvan_install_core::plan::Confirmed> {
        let shown = self.plan.clone()?;
        // Read now, not at the start: plugging the charger in and pressing
        // Enter again is the way on.
        if let Some(p) = (self.power)().filter(|p| p.too_low()) {
            self.error = Some(format!(
                "The battery is at {}%: plug in the charger, then press Enter again. A laptop that dies half way leaves a disk that starts nothing.",
                p.percent.unwrap_or(0)
            ));
            return None;
        }
        // ADR 0069 decision 4, audit IC-1: the plan is made again from the
        // disks as they are now, not as they were when the installer
        // started: a USB disk is named in the order it was found, so
        // another one can have taken the name of the one shown.
        let now = match (self.disks_now)() {
            Ok(d) => d,
            Err(e) => {
                self.error = Some(format!(
                    "The disks cannot be read again ({e}). Nothing was changed."
                ));
                return None;
            }
        };
        if let Some(why) = disks::not_the_same(
            &shown.disk,
            now.iter()
                .find(|d| d.path == shown.disk.path)
                .map(Disk::identity)
                .as_ref(),
        ) {
            self.error = Some(format!(
                "{why} Nothing was changed: go back and look at the summary again."
            ));
            self.take_disks(now);
            return None;
        }
        let confirmed =
            Plan::new(&now, self.answers()).and_then(|p| p.confirm_shown(&shown, &self.live));
        if confirmed.is_err() {
            self.take_disks(now);
        }
        match confirmed {
            // ADR 0025: only from a medium whose check passed.
            Ok(c) if self.medium.allows_install() => {
                self.sure = None;
                self.screen = Screen::Installing;
                self.error = None;
                return Some(c);
            }
            Ok(c) if !self.medium.is_final() => {
                self.sure = None;
                self.pending = Some(c);
                self.error = None;
            }
            Ok(_) => {
                self.sure = None;
                self.error = Some(self.medium.summary());
            }
            Err(e) => self.error = Some(e.to_string()),
        }
        None
    }

    /// The disks as read again: the summary made next shows them, the
    /// same disk kept chosen by its path while it is there.
    fn take_disks(&mut self, now: Vec<Disk>) {
        let chosen = self.disks.get(self.disk).map(|d| d.path.clone());
        self.disk = now
            .iter()
            .position(|d| Some(&d.path) == chosen.as_ref())
            .or_else(|| now.iter().position(Disk::installable))
            .unwrap_or(0);
        self.disks = now;
    }

    /// The recovery key's last group, which *Done* asks to be typed back
    /// (ADR 0027 decision 4): only after a finished install that made one.
    fn recovery_last(&self) -> Option<String> {
        self.recovery
            .as_deref()
            .filter(|_| self.outcome == Some(Ok(())))
            .and_then(|k| k.rsplit('-').next())
            .map(str::to_owned)
    }

    /// *Done* still waits for the recovery key's last group typed back.
    fn recovery_unconfirmed(&self) -> bool {
        self.recovery_last()
            .is_some_and(|last| self.key_back != last)
    }

    /// A key on *Wi-Fi*.
    fn wifi_key(&mut self, k: KeyCode) {
        let Some(w) = self.wifi.as_mut() else {
            self.screen = Screen::Welcome;
            return;
        };
        if w.pending.is_some() {
            return;
        }
        if let Some(t) = w.typing.as_mut() {
            match k {
                KeyCode::Char(c) => {
                    t.push(c);
                    self.error = None;
                }
                KeyCode::Backspace => {
                    t.pop();
                }
                KeyCode::Esc => w.typing = None,
                KeyCode::Enter => w.pending = Some(WAction::Connect),
                _ => {}
            }
            return;
        }
        self.error = None;
        match k {
            KeyCode::Esc => {
                self.wifi = None;
                self.screen = Screen::Welcome;
            }
            KeyCode::Char('r' | 'R') => w.pending = Some(WAction::Scan),
            KeyCode::Enter => {
                if let Some(n) = w.nets.get(w.sel) {
                    if n.kind == "psk" && !n.known {
                        w.typing = Some(String::new());
                    } else {
                        w.pending = Some(WAction::Connect);
                    }
                }
            }
            k => w.sel = step_choice(w.sel, w.nets.len(), k),
        }
    }

    /// Runs what *Wi-Fi* waits for (the event loop calls it after drawing).
    pub fn wifi_step<E: simurvan_system::Exec>(
        &mut self,
        m: &Machine<E>,
        settle: std::time::Duration,
    ) {
        let Some(w) = self.wifi.as_mut() else { return };
        let Some(action) = w.pending.take() else {
            return;
        };
        match action {
            WAction::Scan => {
                w.station = wifi::station(m);
                if let Some(st) = &w.station {
                    wifi::scan(m, st);
                    std::thread::sleep(settle);
                    w.nets = wifi::networks(m, st);
                    w.sel = 0;
                }
            }
            WAction::Connect => {
                let Some(n) = w.nets.get(w.sel).cloned() else {
                    return;
                };
                let pass = w.typing.take().unwrap_or_default();
                match wifi::connect(m, &n, &pass) {
                    Ok(()) => {
                        w.joined = Some(n.name.clone());
                        if let Some(st) = &w.station {
                            w.nets = wifi::networks(m, st);
                        }
                    }
                    Err(e) => {
                        self.error = Some(format!("{}: {e}", n.name));
                        if n.kind == "psk" && !n.known {
                            w.typing = Some(String::new());
                        }
                    }
                }
            }
        }
    }

    /// A key on *Rescue*.
    fn rescue_key(&mut self, k: KeyCode) {
        let Some(r) = self.rescue.as_mut() else {
            self.screen = Screen::Welcome;
            return;
        };
        if r.pending.is_some() {
            return;
        }
        self.error = None;
        match (r.stage, k) {
            (RStage::Pick, KeyCode::Esc) => {
                self.rescue = None;
                self.screen = Screen::Welcome;
            }
            (RStage::Pick, KeyCode::Enter) if !r.found.is_empty() => {
                if r.found.get(r.sel).is_some_and(|f| f.encrypted) {
                    r.stage = RStage::Unlock;
                    r.secret.clear();
                } else {
                    r.pending = Some(RAction::Open);
                }
            }
            (RStage::Pick, k) => r.sel = step_choice(r.sel, r.found.len(), k),
            (RStage::Unlock, KeyCode::Char(c)) => r.secret.push(c),
            (RStage::Unlock, KeyCode::Backspace) => {
                r.secret.pop();
            }
            (RStage::Unlock, KeyCode::Esc) => {
                r.secret.clear();
                r.stage = RStage::Pick;
            }
            (RStage::Unlock, KeyCode::Enter) if !r.secret.is_empty() => {
                r.pending = Some(RAction::Open);
            }
            (RStage::Menu, KeyCode::Esc) => r.pending = Some(RAction::Close),
            (RStage::Menu, KeyCode::Enter) => {
                let job = match r.menu {
                    0 => Some(rescue::Job::Factory),
                    2 => Some(rescue::Job::Boot),
                    3 => Some(rescue::Job::Doctor),
                    _ => None,
                };
                match (r.menu, job) {
                    (1, _) => r.pending = Some(RAction::List),
                    (4, _) => {
                        r.shell = true;
                        self.quit = true;
                    }
                    (5, _) => r.pending = Some(RAction::Close),
                    // Going back changes the system: asked once.
                    (_, Some(j @ rescue::Job::Factory)) if r.armed.as_ref() != Some(&j) => {
                        r.armed = Some(j);
                    }
                    (_, Some(j)) => {
                        r.armed = None;
                        r.pending = Some(RAction::Run(j));
                    }
                    _ => {}
                }
            }
            (RStage::Menu, k) => {
                r.menu = step_choice(r.menu, RESCUE_MENU.len(), k);
                r.armed = None;
            }
            (RStage::Snapshots, KeyCode::Esc) => {
                r.stage = RStage::Menu;
                r.armed = None;
            }
            (RStage::Snapshots, KeyCode::Enter) => {
                if let Some(&(n, _)) = r.snaps.get(r.snap) {
                    let j = rescue::Job::Rollback(n);
                    if r.armed.as_ref() == Some(&j) {
                        r.armed = None;
                        r.pending = Some(RAction::Run(j));
                    } else {
                        r.armed = Some(j);
                    }
                }
            }
            (RStage::Snapshots, k) => {
                r.snap = step_choice(r.snap, r.snaps.len(), k);
                r.armed = None;
            }
            (RStage::Result, KeyCode::Enter | KeyCode::Esc) => r.stage = RStage::Menu,
            _ => {}
        }
    }

    /// Runs what the repair waits for, through `m` (the event loop calls
    /// it after drawing, so the screen says what is being done).
    pub fn rescue_step<E: simurvan_system::Exec>(&mut self, m: &Machine<E>) {
        let Some(r) = self.rescue.as_mut() else {
            return;
        };
        let Some(action) = r.pending.take() else {
            return;
        };
        match action {
            RAction::Find => {
                r.sel = 0;
                r.found = rescue::find(m).unwrap_or_else(|e| {
                    self.error = Some(e);
                    Vec::new()
                });
            }
            RAction::Open => {
                let Some(f) = r.found.get(r.sel).cloned() else {
                    return;
                };
                let secret = std::mem::take(&mut r.secret);
                match rescue::open(m, &f, &secret) {
                    Ok(()) => {
                        r.opened = true;
                        r.stage = RStage::Menu;
                        r.menu = 0;
                    }
                    Err(e) => self.error = Some(e),
                }
            }
            RAction::List => match rescue::snapshots(m) {
                Ok(snaps) => {
                    r.snaps = snaps;
                    r.snap = 0;
                    if r.snaps.is_empty() {
                        self.error = Some("it has no snapshots".into());
                    } else {
                        r.stage = RStage::Snapshots;
                    }
                }
                Err(e) => self.error = Some(format!("its snapshots cannot be listed: {e}")),
            },
            RAction::Run(j) => {
                let (ok, out) = rescue::run(m, &j);
                r.out = std::iter::once(format!(
                    "{}: {}",
                    j.label(),
                    if ok { "done" } else { "failed" }
                ))
                .chain(
                    out.lines()
                        .map(|l| l.chars().filter(|c| !c.is_control()).collect()),
                )
                .collect();
                r.stage = RStage::Result;
                // Kept whole, like the install's own log.
                let log = m.path(REPAIR_LOG);
                if let Some(d) = log.parent() {
                    let _ = std::fs::create_dir_all(d);
                }
                let _ = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(&log)
                    .and_then(|mut f| {
                        use std::io::Write as _;
                        writeln!(f, "{}", r.out.join("\n"))
                    });
            }
            RAction::Close => {
                // A mapping that stays open is said (audit IM-05); the
                // next unlock closes it first.
                if let Err(e) = rescue::close(m) {
                    self.error = Some(e);
                }
                self.rescue = None;
                self.screen = Screen::Welcome;
            }
        }
    }

    /// A key on a list with search (*Keyboard*, or the time zone on
    /// *Region*): search, move, take, or go back.
    fn picker_key(&mut self, k: KeyCode, is_zone: bool) {
        let zones = &self.zones;
        let maps = &self.maps;
        let picker = if is_zone {
            &mut self.zone
        } else {
            &mut self.map
        };
        let refilter = |p: &mut Picker| {
            p.shown = if is_zone {
                regions::filter(zones, &p.query)
            } else {
                regions::filter_keymaps(maps, &p.query)
            };
            p.sel = 0;
        };
        if picker.nav(k) {
            return;
        }
        match k {
            KeyCode::Char(c) => {
                picker.query.push(c);
                refilter(picker);
                self.error = None;
            }
            KeyCode::Backspace => {
                picker.query.pop();
                refilter(picker);
            }
            KeyCode::Enter if picker.current().is_none() => {
                self.error = Some(format!("nothing matches \u{201c}{}\u{201d}", picker.query));
            }
            KeyCode::Enter if is_zone => match Plan::new(&self.disks, self.answers()) {
                Ok(p) => {
                    self.plan = Some(p);
                    self.focus = 0;
                    self.sure = None;
                    self.screen = Screen::Summary;
                    self.error = None;
                }
                Err(e) => self.error = Some(e.to_string()),
            },
            // The keyboard works from here on: what is typed next (the
            // passphrase, the password) is typed as it will be at boot.
            KeyCode::Enter => {
                let map = self.keymap();
                match (self.loadkeys)(&map) {
                    Ok(()) => {
                        self.loaded = Some(map);
                        self.screen = Screen::Disk;
                        self.error = None;
                    }
                    Err(e) => self.error = Some(format!("keyboard {map} could not be loaded: {e}")),
                }
            }
            KeyCode::Esc => {
                self.screen = if is_zone {
                    Screen::You
                } else {
                    Screen::Welcome
                };
                self.error = None;
            }
            _ => {}
        }
    }

    /// The bar and the time left for where the install is now.
    #[must_use]
    pub fn estimate(&self) -> Estimate {
        let n = steps::STEPS.len();
        if self.done_steps >= n || matches!(self.outcome, Some(Ok(()))) {
            return Estimate {
                permille: 1000,
                left: None,
            };
        }
        estimate(
            match self.source {
                Source::Image => &PACE_IMAGE,
                Source::Online => &PACE_ONLINE,
            },
            self.done_steps,
            self.step,
            self.step_began.map_or(0, |t| t.elapsed().as_secs()),
            self.part,
            self.began.map_or(0, |t| t.elapsed().as_secs()),
        )
    }

    pub fn event(&mut self, e: &Event) {
        match e {
            Event::Start(i, _) => {
                self.step = Some(*i);
                self.step_files = 0;
                self.step_seen = 0;
                self.part = None;
                let now = Instant::now();
                self.began.get_or_insert(now);
                self.step_began = Some(now);
            }
            Event::Done(i) => {
                self.done_steps = *i + 1;
                if let (Some(t), Some(slot)) = (self.step_began, self.took.get_mut(*i)) {
                    *slot = Some(t.elapsed().as_secs());
                }
            }
            Event::Note(n) => self.notes.push(n.clone()),
            Event::Progress(done, total) => self.part = Some((*done, *total)),
            Event::Detail(d) => {
                self.step_seen += 1;
                if d.starts_with('/') || d.starts_with("./") {
                    self.step_files += 1;
                }
                if self.log.len() == LOG_KEEP {
                    self.log.pop_front();
                }
                self.log.push_back(d.clone());
            }
        }
    }

    /// *Done* after an install that finished and let go of its disk: the
    /// lock goes then. Nothing of this run is mounted or open any more, so a
    /// second installer's cleanup touches none of it, and the repair on
    /// another console can open the new system while this one still waits
    /// on *Done* for the USB stick to come out. A stopped install keeps the
    /// lock: its mounts are still there, and R runs it again.
    pub fn lets_go_of_the_lock(&self) -> bool {
        self.screen == Screen::Done
            && matches!(self.outcome, Some(Ok(())))
            && matches!(self.closed, Some(Ok(())))
    }

    /// R on a stopped install: the same plan from its first step, the
    /// screen as it was when it began. Step 1 releases what the stopped run
    /// left mounted or open and removes an unfinished free-space install
    /// (ADR 0023), so running it again is the documented way back.
    pub fn again(&mut self) -> Option<simurvan_install_core::plan::Confirmed> {
        let c = self.ran.clone()?;
        self.screen = Screen::Installing;
        self.step = None;
        self.done_steps = 0;
        self.notes.clear();
        self.outcome = None;
        self.closed = None;
        self.details = false;
        self.log.clear();
        self.step_files = 0;
        self.step_seen = 0;
        self.began = None;
        self.step_began = None;
        self.finished_in = None;
        self.part = None;
        self.took = vec![None; steps::STEPS.len()];
        self.anim = 0;
        self.hide_log = false;
        Some(c)
    }

    /// What a stopped install changed on the disk, in words (ADR 0023
    /// decision 8): before the partition step nothing; a free-space
    /// install never touched the other partitions.
    pub fn what_changed(&self) -> &'static str {
        let free = self
            .plan
            .as_ref()
            .is_some_and(|p| p.answers.install == Install::Free);
        let touched = self.step.is_some_and(|s| s >= 1);
        match (touched, free) {
            (false, _) => "Nothing on the disk was changed.",
            (true, true) => {
                "Only the free space was used; every other partition is as it was. Start the installer again: it reuses that space."
            }
            (true, false) => {
                "The disk was erased but Simurvan is not complete, so it will not boot as it is. Start the installer again: it begins by erasing the disk."
            }
        }
    }
}

/// Seconds each step takes on the reference machine (ISO E2E: a 4-core
/// VM, the image on a virtio disk), offline from the image and online. Only
/// the shares matter: the machine's own pace, measured as the install goes,
/// scales them into the time left.
const PACE_IMAGE: [u32; steps::STEPS.len()] = [1, 1, 1, 1, 1, 1, 44, 3, 1, 8, 2, 2];
const PACE_ONLINE: [u32; steps::STEPS.len()] = [2, 1, 1, 1, 1, 300, 120, 3, 1, 8, 2, 2];
/// No time left is shown before this much of the work, nor before this
/// many seconds: too early, the pace is a guess.
const LEFT_AFTER_PERMILLE: u64 = 100;
const LEFT_AFTER_SECS: u64 = 8;

/// Where the base system comes from: which step takes the time.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Source {
    /// The system image on the medium (offline).
    Image,
    /// Downloaded packages.
    Online,
}

/// How far the install is and, once the pace is known, the time left.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Estimate {
    /// 0 to 1000: the work done, each step weighed by the time it takes.
    pub permille: u16,
    /// Seconds left, when the pace is known.
    pub left: Option<u64>,
}

/// The estimate for steps `done` finished, step `current` running for
/// `in_step` seconds and `part` of the way through (when it says), the
/// whole install `elapsed` seconds in.
#[must_use]
pub fn estimate(
    pace: &[u32],
    done: usize,
    current: Option<usize>,
    in_step: u64,
    part: Option<(u64, u64)>,
    elapsed: u64,
) -> Estimate {
    let total: u64 = pace.iter().map(|&w| u64::from(w)).sum::<u64>().max(1);
    let done = done.min(pace.len());
    // In thousandths of a second of reference time.
    let mut work: u64 = pace[..done].iter().map(|&w| u64::from(w) * 1000).sum();
    if let Some(i) = current.filter(|&i| i >= done && i < pace.len()) {
        let w = u64::from(pace[i]) * 1000;
        // What the step says, else its time so far against the reference,
        // never the whole step until it is done.
        let frac = match part {
            Some((d, t)) if t > 0 => d.min(t) * 1000 / t,
            _ => (in_step * 1000 * 1000 / w.max(1)).min(900),
        };
        work += w * frac.min(990) / 1000;
    }
    let permille = (work / total).min(1000);
    let left = (permille >= LEFT_AFTER_PERMILLE && elapsed >= LEFT_AFTER_SECS && permille < 1000)
        .then(|| elapsed * (1000 - permille) / permille.max(1));
    Estimate {
        permille: u16::try_from(permille).unwrap_or(1000),
        left,
    }
}

/// The time left as the person reads it: whole minutes, never a promise
/// to the second.
fn fmt_left(s: u64) -> String {
    match s {
        0..=59 => "under a minute left".to_owned(),
        60..=119 => "about 1 minute left".to_owned(),
        _ => format!("about {} minutes left", (s + 30) / 60),
    }
}

/// `75s` as the steps show it: `1m 15s`.
fn fmt_secs(s: u64) -> String {
    if s < 60 {
        format!("{s}s")
    } else {
        format!("{}m {:02}s", s / 60, s % 60)
    }
}

/// A tool's text as the console can show it: a tab as a space, no other
/// control character (see [`fit`]).
fn printable(text: &str) -> String {
    text.chars()
        .filter_map(|c| match c {
            '\t' => Some(' '),
            c if c.is_control() => None,
            c => Some(c),
        })
        .collect()
}

/// A line cut to `room` characters, with an ellipsis when cut. A tool's
/// line can carry a tab (efibootmgr's) or an escape sequence: the console
/// moves its cursor for those and the screen no longer matches what the
/// interface thinks it drew (text left behind past the card's edge on
/// Done), so a tab becomes a space and every other control character goes.
fn fit(text: &str, room: usize) -> String {
    let text = printable(text);
    if text.chars().count() <= room {
        return text;
    }
    let mut t: String = text.chars().take(room.saturating_sub(1)).collect();
    t.push('\u{2026}');
    t
}

/// The machine's disks as they are now, the ISO's own refused as at the
/// start ([`run`]).
fn disks_now() -> Result<Vec<Disk>, String> {
    let m = Machine::system();
    let boot = disks::boot_disk(&m);
    disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())
}

/// Whether the kernel's command line asks for a screen reader: the ISO's
/// *with a screen reader* entry adds `accessibility=on` (ADR 0026), and
/// archiso's own scripts take any `accessibility=` but `off` as asking.
pub fn speaks(cmdline: Option<&str>) -> bool {
    cmdline.is_some_and(|c| {
        c.split_whitespace().any(|w| {
            w.strip_prefix("accessibility=")
                .is_some_and(|v| !matches!(v, "off" | "0" | "no"))
        })
    })
}

/// Every repair job's output, on the live system.
pub const REPAIR_LOG: &str = "/run/simurvan/repair.log";

/// The guided install, on this terminal. With `reboot`, a finished install
/// restarts the machine when the user leaves the last screen; without
/// (`--no-reboot`), it only unmounts the new system and returns to the shell.
pub fn run(reboot: bool) -> Result<(), String> {
    let started = Instant::now();
    let m = Machine::system();
    let checks = preflight::checks(&m);
    // Held until the install is done with its disk (audit RX-IN-1): a
    // second installer is refused before it touches this one's install.
    let lock = instance::claim(&m, &Env::default(), &instance::this_process())?;
    let boot = disks::boot_disk(&m);
    let found = disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())?;
    let report = hardware::gather(&m, &report_disks(&found, boot.as_deref()))?;
    let mut app = App::new(checks, found);
    app.lock = Some(lock);
    app.load_zones(Path::new("/usr/share/zoneinfo"));
    app.load_keyboards(
        Path::new(regions::KBD_MODEL_MAP),
        Path::new("/usr/share/kbd/keymaps"),
    );
    app.model = answers::machine_model(Path::new("/"));
    app.set_hardware(report);
    app.hardware_plan = steps::hardware_preview(&m, &Env::default());
    app.reboot = reboot;
    app.rgb = true_colour(
        std::env::var("TERM").ok().as_deref(),
        std::env::var("COLORTERM").ok().as_deref(),
    );
    app.loadkeys = loadkeys_now;
    app.speech = speaks(std::fs::read_to_string("/proc/cmdline").ok().as_deref());
    // Welcome arrives: one wave of light over the bird (ADR 0177). With a
    // screen reader nothing moves, so it is there as it stays.
    if !app.speech {
        app.since = 0;
    }
    app.source = if simurvan_install_core::image::present(&m) {
        Source::Image
    } else {
        Source::Online
    };
    // A panic must not leave the console raw, blank and recoloured: put it
    // back, then let the default hook print the message on a usable screen.
    // The install thread's panic is caught and shown on *Done*
    // (spawn_install): putting the console back there would leave the
    // event loop drawing on a cooked screen, so only its text is kept.
    let default_hook = std::panic::take_hook();
    let main_thread = std::thread::current().id();
    std::panic::set_hook(Box::new(move |info| {
        let here = std::thread::current();
        if here.id() == main_thread {
            restore_terminal();
            default_hook(info);
        } else if here.name() == Some(INSTALL_THREAD) {
            INSTALL_PANIC.with(|p| *p.borrow_mut() = Some(info.to_string()));
        } else {
            default_hook(info);
        }
    }));
    // The live ISO's Simurgh has shown while the machine was read; it goes
    // now, right before the first frame (ADR 0070).
    hand_over_boot_screen(&m);
    // Without the palette the installer still works, in the terminal's
    // own colours; the log says why.
    if let Err(why) = theme::set_palette(true, std::env::var("TERM").ok().as_deref()) {
        InstallLog::new(Path::new(INSTALL_LOG)).line(&format!("the console: {why}"));
    }
    crossterm::terminal::enable_raw_mode().map_err(|e| e.to_string())?;
    discard_typed_ahead();
    let mut out = std::io::stdout();
    let _ = crossterm::execute!(
        out,
        crossterm::terminal::EnterAlternateScreen,
        crossterm::cursor::Hide
    );
    let mut term = Terminal::new(ratatui::backend::CrosstermBackend::new(std::io::stdout()))
        .map_err(|e| e.to_string())?;
    let up = Up {
        terminal: own_terminal(),
        started,
    };
    let r = event_loop(&mut term, &mut app, &up);
    restore_terminal();
    r?;
    if app.rescue.as_ref().is_some_and(|r| r.shell) {
        say!("The installed system is mounted at /mnt.");
        say!(
            "  arch-chroot /mnt     work inside it (simurvan doctor, simurvan rollback --list, ...)"
        );
        say!("  umount -R /mnt       let it go when done; then reboot");
        return Ok(());
    }
    if let Some(r) = app.rescue.as_ref().filter(|r| r.opened) {
        let _ = r;
        if let Err(e) = rescue::close(&m) {
            crate::warn(&e);
        }
    }
    // The disk was let go of before Done showed (start_install).
    if app.outcome == Some(Ok(())) && reboot {
        let _ = simurvan_system::Exec::output(&m.exec, "systemctl", &["reboot"]);
    }
    Ok(())
}

/// Whether the terminal draws true colour: not the Linux console (its
/// sixteen slots are set to the palette), and a terminal that says so.
pub fn true_colour(term: Option<&str>, colorterm: Option<&str>) -> bool {
    term != Some("linux") && matches!(colorterm, Some("truecolor" | "24bit"))
}

/// The disks the hardware report covers: every disk but the boot medium.
pub fn report_disks(found: &[Disk], boot: Option<&str>) -> Vec<String> {
    found
        .iter()
        .filter(|d| Some(d.path.as_str()) != boot)
        .map(|d| d.path.clone())
        .collect()
}

/// Why the guided install does not take `disk`, if it does not: the one
/// rule the *Disk* screen, its Enter and `simurvan-installer --disks`
/// (ADR 0310) all read, so what a test is told is what a person sees. The
/// disk's own refusal (the medium, too small, read-only) comes first, as
/// the screen says it under the row; then the hardware report's stop on it
/// (its health).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal<'a> {
    /// The disk refuses itself (`Disk.refused`), in words.
    Disk(&'a str),
    /// The hardware report stops an install to it.
    Hardware(&'a hardware::Item),
}

impl Refusal<'_> {
    /// The reason in words, without the disk's name.
    pub fn words(self) -> String {
        match self {
            Refusal::Disk(why) => why.to_owned(),
            Refusal::Hardware(i) => format!("{}; {}", i.found, i.todo),
        }
    }
}

/// See [`Refusal`].
pub fn refusal<'a>(disk: &'a Disk, report: &'a Report) -> Option<Refusal<'a>> {
    disk.refused
        .as_deref()
        .map(Refusal::Disk)
        .or_else(|| report.refuses(&disk.path).map(Refusal::Hardware))
}

/// The terminal this process reads its keys from (`/dev/tty2`), as the
/// kernel names its standard input; for the log line of [`Up`].
fn own_terminal() -> String {
    std::fs::read_link("/proc/self/fd/0").map_or_else(
        |_| "an unknown terminal".to_owned(),
        |p| p.display().to_string(),
    )
}

/// Keys that waited on this terminal before the interface was up (pressed
/// while the ISO booted, or left over from an earlier run on the same
/// console) are thrown away: a stray Esc in them would leave the installer
/// at its first screen before anyone saw it.
fn discard_typed_ahead() {
    let _ = rustix::termios::tcflush(std::io::stdin(), rustix::termios::QueueSelector::IFlush);
}

/// The console as it was before [`run`]: cooked, main screen, cursor shown,
/// its own colours.
fn restore_terminal() {
    let _ = crossterm::terminal::disable_raw_mode();
    let _ = crossterm::execute!(
        std::io::stdout(),
        crossterm::terminal::LeaveAlternateScreen,
        crossterm::cursor::Show
    );
    // The same terminal that refused the palette refuses this too, and
    // the log already says why.
    let _ = theme::set_palette(false, std::env::var("TERM").ok().as_deref());
}

/// The interface until the user leaves it. However it ends, a running
/// install ends first ([`leave`]).
fn event_loop<B: Backend>(term: &mut Terminal<B>, app: &mut App, up: &Up) -> Result<(), String> {
    let (tx, rx) = mpsc::channel::<Result<Event, Finished>>();
    let mut log = InstallLog::new(Path::new(INSTALL_LOG));
    let mut worker = None;
    let r = attend(term, app, &tx, &rx, &mut log, &mut worker, up);
    leave(r, app, &rx, &mut log, &mut worker)
}

/// What [`READS_KEYS`] says once the interface is up: the terminal it
/// reads, and when the process started (everything before the first frame
/// is read from the machine first, and on a busy one that takes seconds).
struct Up {
    terminal: String,
    started: Instant,
}

/// The line [`INSTALL_LOG`] gets once per run, the moment the interface
/// reads keys (ADR 0153): keys typed earlier were thrown away
/// ([`discard_typed_ahead`]), keys typed from here on are answered. The
/// ISO E2E types nothing on a console before this line names it
/// (`e2e_tui_up`, tests/e2e/live-lib.sh), instead of after a fixed pause.
pub const READS_KEYS: &str = "the interface reads keys on";

/// Draws `app` and answers its keys, starting the install when it is
/// confirmed. An error is the console's (a draw, poll or read that failed:
/// a hung-up or unplugged console, `EIO`).
fn attend<B: Backend>(
    term: &mut Terminal<B>,
    app: &mut App,
    tx: &Progress,
    rx: &mpsc::Receiver<Result<Event, Finished>>,
    log: &mut InstallLog,
    worker: &mut Option<std::thread::JoinHandle<()>>,
    up: &Up,
) -> Result<(), String> {
    let m = Machine::system();
    let mut watch = medium::Watch::new(std::time::Instant::now());
    let mut last = app.screen;
    first_frame(term, app, log, up)?;
    loop {
        if let Some(confirmed) = app.set_medium(watch.verdict(&m, std::time::Instant::now())) {
            *worker = begin_install(app, log, tx, confirmed);
        }
        if app.screen != last {
            app.came_from = last;
            last = app.screen;
            app.fade = 0;
            app.since = 0;
        }
        term.draw(|f| draw(f, app)).map_err(|e| e.to_string())?;
        if app.rescue.as_ref().is_some_and(|r| r.pending.is_some()) {
            app.rescue_step(&m);
            continue;
        }
        if app.wifi.as_ref().is_some_and(|w| w.pending.is_some()) {
            app.wifi_step(&m, std::time::Duration::from_secs(4));
            continue;
        }
        receive(app, rx, log, worker);
        if app.lock.is_some() && app.lets_go_of_the_lock() {
            app.lock = None;
        }
        if app.quit {
            return Ok(());
        }
        let animating = app.screen == Screen::Done && app.anim < app.anim_len() + SETTLE_FRAMES;
        let flapping = animating && app.outcome == Some(Ok(()));
        let frame = if flapping { FLAP_FRAME } else { FRAME };
        if event::poll(frame).map_err(|e| e.to_string())? {
            if let Ev::Key(k) = event::read().map_err(|e| e.to_string())?
                && let Some(confirmed) = app.key(k)
            {
                *worker = begin_install(app, log, tx, confirmed);
            }
        } else {
            app.tick = app.tick.wrapping_add(1);
            app.fade = (app.fade + 1).min(FADE_FRAMES);
            app.since = (app.since + 1).min(SINCE_MAX);
            if animating {
                app.anim += 1;
            }
        }
    }
}

/// The first frame on the screen, then [`READS_KEYS`] in the log: what
/// [`attend`] does next is read keys (typed-ahead ones were thrown away
/// before the frame, [`discard_typed_ahead`]). A frame that could not be
/// drawn says nothing: the interface is not up.
fn first_frame<B: Backend>(
    term: &mut Terminal<B>,
    app: &App,
    log: &mut InstallLog,
    up: &Up,
) -> Result<(), String> {
    term.draw(|f| draw(f, app)).map_err(|e| e.to_string())?;
    log.reads_keys(&up.terminal, up.started.elapsed());
    Ok(())
}

/// The install confirmed: the log says what it begins with (the stick's
/// check, what the hardware table adds: kept off the screen, ADR 0069),
/// then the install's thread starts.
fn begin_install(
    app: &mut App,
    log: &mut InstallLog,
    tx: &Progress,
    confirmed: simurvan_install_core::plan::Confirmed,
) -> Option<std::thread::JoinHandle<()>> {
    app.ran = Some(confirmed.clone());
    // No outcome until this install's thread sends one (see `receive`).
    app.outcome = None;
    log_begins(app, log);
    start_install(tx, confirmed)
}

/// An install's first lines in the log: what the screens leave out.
fn log_begins(app: &App, log: &mut InstallLog) {
    log.begin();
    log.line(&format!("the USB stick: {}", app.medium.summary()));
    // The report as read, whole: the screens show only what stops the
    // install (Welcome, Disk) and one note (Summary), never device paths,
    // kernel modules or PCI ids (ADR 0084).
    for i in &app.hardware.items {
        log.line(format!("report: {:?} {}: {} {}", i.level, i.what, i.found, i.todo).trim_end());
    }
    for l in &app.hardware_plan {
        log.line(&format!("hardware: {l}"));
    }
}

/// The interface is over. When it ended on the console's error with the
/// install still running, the install is waited for: the thread is never
/// left to the process's exit, which would stop it in the middle of a step
/// (a partition table written, the packages half in, the disk unlocked).
/// What the console could not show goes to [`INSTALL_LOG`] as always, and
/// the error says how the install ended.
fn leave(
    r: Result<(), String>,
    app: &mut App,
    rx: &mpsc::Receiver<Result<Event, Finished>>,
    log: &mut InstallLog,
    worker: &mut Option<std::thread::JoinHandle<()>>,
) -> Result<(), String> {
    let Err(console) = r else { return Ok(()) };
    if worker.is_none() {
        return Err(console);
    }
    while worker.is_some() {
        std::thread::sleep(Duration::from_millis(100));
        receive(app, rx, log, worker);
    }
    let how = match &app.outcome {
        Some(Ok(())) => "it finished".to_owned(),
        Some(Err(e)) => format!("it stopped: {e}"),
        None => "how it ended is not known".to_owned(),
    };
    Err(format!(
        "the console failed ({console}) during the install, which was let run to its end: {how}; every step is in {INSTALL_LOG}"
    ))
}

/// Every line of every install run since the live system started, for the
/// person and for a bug report: the details view keeps only the newest
/// [`LOG_KEEP`]. In RAM on the live system; never the password's hash (the
/// steps mask it before it is an event).
pub const INSTALL_LOG: &str = "/run/simurvan/install.log";

/// [`INSTALL_LOG`], appended to as events arrive. A log that cannot be
/// written never stops an install: it is only left out.
pub struct InstallLog {
    file: Option<std::fs::File>,
    began: Instant,
}

impl InstallLog {
    pub fn new(path: &Path) -> Self {
        let file = path
            .parent()
            .map(std::fs::create_dir_all)
            .and_then(Result::ok)
            .and_then(|()| {
                std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(path)
                    .ok()
            });
        Self {
            file,
            began: Instant::now(),
        }
    }

    fn line(&mut self, text: &str) {
        use std::io::Write as _;
        let t = self.began.elapsed().as_secs();
        if let Some(f) = &mut self.file
            && writeln!(f, "[{:>4}s] {}", t, printable(text)).is_err()
        {
            self.file = None;
        }
    }

    /// [`READS_KEYS`] on `terminal`, `took` after the process started.
    pub fn reads_keys(&mut self, terminal: &str, took: Duration) {
        self.line(&format!(
            "{READS_KEYS} {terminal} ({:.1} s after the installer started)",
            took.as_secs_f64()
        ));
    }

    pub fn begin(&mut self) {
        self.began = Instant::now();
        self.line("=== install begins");
    }

    pub fn event(&mut self, e: &Event) {
        match e {
            Event::Start(i, name) => self.line(&format!("==> [{}] {name}", i + 1)),
            Event::Done(i) => self.line(&format!(" ok [{}]", i + 1)),
            Event::Note(n) => self.line(&format!("    {n}")),
            Event::Detail(d) => self.line(&format!("      {d}")),
            Event::Progress(..) => {}
        }
    }

    pub fn end(&mut self, outcome: &Result<(), String>) {
        match outcome {
            Ok(()) => self.line("=== installed"),
            Err(e) => self.line(&format!("=== stopped: {e}")),
        }
    }
}

/// How the install ended, and, after one that finished, how letting go of
/// its disk went.
type Finished = (Result<(), String>, Option<Result<(), String>>);
type Progress = mpsc::Sender<Result<Event, Finished>>;

/// The install, in its own thread, reporting to the event loop. A finished
/// one lets go of its disk here, before *Done* shows.
fn start_install(
    tx: &Progress,
    confirmed: simurvan_install_core::plan::Confirmed,
) -> Option<std::thread::JoinHandle<()>> {
    spawn_install(tx, move |progress| {
        let m = Machine::system();
        let env = Env::default();
        crate::forget_released(&m);
        let r = steps::install(&m, &env, &confirmed, progress);
        let closed = r.is_ok().then(|| {
            progress(Event::Detail(
                "writing everything to the disk and letting go of it".into(),
            ));
            crate::finish(&m, &env)
        });
        (r.map_err(|e| e.to_string()), closed)
    })
}

/// What *Done* says to anyone leaving before the recovery key's last group
/// was typed back.
const TYPE_THE_KEY_BACK: &str = "Type the recovery key's last 6 digits first: if the passphrase is lost, it is the only way in.";

/// The install thread's name: the panic hook in [`run`] leaves the
/// console alone for it (the event loop still draws on it) and keeps its
/// message for [`spawn_install`] instead.
const INSTALL_THREAD: &str = "simurvan-install";

thread_local! {
    /// The panic hook's text (message and where) for a panic in the
    /// install thread, taken by [`spawn_install`] for *Done* and the log.
    static INSTALL_PANIC: std::cell::RefCell<Option<String>> =
        const { std::cell::RefCell::new(None) };
}

/// Runs `job` in the install thread: its events and then its outcome go
/// to the event loop through `tx`. A panic in `job` is an outcome too, a
/// failed install that says it stopped unexpectedly; without it the screen
/// stayed on *Installing*, where Ctrl+C is refused, with nothing running.
/// When the thread cannot be started, that failure is the outcome.
fn spawn_install<F>(tx: &Progress, job: F) -> Option<std::thread::JoinHandle<()>>
where
    F: FnOnce(&mut dyn FnMut(Event)) -> Finished + Send + 'static,
{
    let worker_tx = tx.clone();
    let started = std::thread::Builder::new()
        .name(INSTALL_THREAD.into())
        .spawn(move || {
            let events = worker_tx.clone();
            let mut progress = move |e| {
                let _ = events.send(Ok(e));
            };
            let finished =
                std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| job(&mut progress)))
                    .unwrap_or_else(|payload| {
                        let what = INSTALL_PANIC
                            .with(|p| p.borrow_mut().take())
                            .unwrap_or_else(|| panic_text(payload.as_ref()));
                        (Err(stopped_unexpectedly(&what)), None)
                    });
            let _ = worker_tx.send(Err(finished));
        });
    match started {
        Ok(handle) => Some(handle),
        Err(e) => {
            let _ = tx.send(Err((
                Err(format!("the install could not start its thread: {e}")),
                None,
            )));
            None
        }
    }
}

/// A panic's message, from its payload (`panic!` gives `&str` or `String`).
fn panic_text(payload: &(dyn std::any::Any + Send)) -> String {
    payload
        .downcast_ref::<&str>()
        .map(|s| (*s).to_owned())
        .or_else(|| payload.downcast_ref::<String>().cloned())
        .unwrap_or_else(|| "a panic without a message".into())
}

/// The outcome of an install whose thread ended without one of its own.
fn stopped_unexpectedly(what: &str) -> String {
    format!(
        "the installer stopped unexpectedly ({}); this is a bug in Simurvan, please report it with {INSTALL_LOG}",
        what.trim().replace('\n', ": ")
    )
}

/// The install thread's events and outcome, into `app` and the log. A
/// thread that ended without sending its outcome (it is sent last, so it
/// is here once the thread is over) is a failed install, said as such.
/// The outcome can arrive one poll before the thread is seen to end (it
/// still has to return after the send): heard on any poll, it is never
/// taken back. While a thread runs `app.outcome` is `None`: a new install
/// starts without one ([`begin_install`], [`App::again`]).
fn receive(
    app: &mut App,
    rx: &mpsc::Receiver<Result<Event, Finished>>,
    log: &mut InstallLog,
    worker: &mut Option<std::thread::JoinHandle<()>>,
) {
    let ended = worker
        .as_ref()
        .is_some_and(std::thread::JoinHandle::is_finished);
    while let Ok(msg) = rx.try_recv() {
        match msg {
            Ok(e) => {
                log.event(&e);
                app.event(&e);
            }
            Err(finished) => install_finished(app, log, finished),
        }
    }
    if !ended {
        return;
    }
    if let Some(handle) = worker.take() {
        let joined = handle.join();
        if app.outcome.is_none() {
            let what = joined.err().map_or_else(
                || "its thread ended without saying how the install went".to_owned(),
                |payload| panic_text(payload.as_ref()),
            );
            install_finished(app, log, (Err(stopped_unexpectedly(&what)), None));
        }
    }
}

/// The install ended: *Done* shows how.
fn install_finished(app: &mut App, log: &mut InstallLog, (outcome, closed): Finished) {
    log.end(&outcome);
    app.recovery = outcome
        .is_ok()
        .then(|| std::fs::read_to_string(steps::RECOVERY_KEY).ok())
        .flatten()
        .map(|k| k.trim().to_owned());
    app.finished_in = app.began.map(|t| t.elapsed().as_secs());
    app.outcome = Some(outcome);
    app.closed = closed;
    app.screen = Screen::Done;
}

/// The live ISO's boot screen (iso/profile/airootfs/usr/local/lib/simurvan/
/// boot-screen, ADR 0070): Plymouth is not quit when the boot ends, so the
/// Simurgh shows until the installer is about to draw; this paints the
/// console's night, deactivates Plymouth, gives tty1 back to text mode and
/// the console's framebuffer to the screen, and only then quits Plymouth (no
/// black frame between the Simurgh and the night), then sets the font. Nothing on a system without it (looked for under the
/// machine's root); a failure leaves the screen as it is (the installer
/// draws all the same).
const BOOT_SCREEN: &str = "/usr/local/lib/simurvan/boot-screen";

fn hand_over_boot_screen<E: simurvan_system::Exec>(m: &Machine<E>) {
    if m.path(BOOT_SCREEN).exists() {
        let _ = m.exec.output(BOOT_SCREEN, &["handover"]);
    }
}

/// Loads `map` on the console now (kbd's `loadkeys`): what is typed next
/// already follows it.
fn loadkeys_now(map: &str) -> Result<(), String> {
    answers::check_keymap(map)?;
    let m = Machine::system();
    simurvan_system::Exec::output(&m.exec, "loadkeys", &[map])
        .map(|_| ())
        .map_err(|e| e.to_string())
}

/// The hardware report the rendered screens show: a laptop with hybrid
/// graphics and Wi-Fi firmware missing.
fn sample_report() -> Report {
    Report::parse(concat!(
        "ok\tfirmware\tUEFI\n",
        "ok\tsecure boot\toff\n",
        "ok\tgpu\tIntel Corporation TigerLake-LP GT2 [Iris Xe Graphics], driver i915 with Mesa\n",
        "note\tgpu\tNVIDIA Corporation GA106M [GeForce RTX 3060 Mobile / Max-Q]: Turing or newer, driver nvidia-open (NVIDIA's open kernel modules)\tthe desktop runs on the other GPU; Simurvan adds this one's driver in the install when it can download it, otherwise at the first boot with a network\n",
        "note\twifi\tIntel Corporation Wi-Fi 6 AX201, driver iwlwifi, firmware missing: iwlwifi-QuZ-a0-hr-b0-77.ucode\tWi-Fi will not work until that firmware is installed: use a cable for the install\n",
        "ok\tbluetooth\thci0\n",
        "ok\tmemory\t15751 MiB\n",
        "ok\tdisk /dev/nvme0n1\tthe disk reports itself healthy\n",
    ))
}

/// What the sample laptop gets (ADR 0042 H2a), as the preview says it.
fn sample_plan() -> Vec<String> {
    vec![
        "intel-gpu: intel-media-driver, vulkan-intel (an Intel GPU, Gen8 (Broadwell) or newer: Vulkan through Mesa, video decoding through intel-media-driver)".into(),
        "nvidia-turing-and-newer: pending, nvidia-open, nvidia-utils not in the system image on this medium, and an install from the image downloads nothing (nvidia-open, nvidia-utils; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1 not installed)".into(),
    ]
}

/// Every screen with example data, as text, into `dir` (`--render DIR`):
/// what the screens look like without a machine, for review and docs.
///
/// # Errors
///
/// Fails when a file cannot be written.
#[allow(clippy::too_many_lines, reason = "one example per screen")]
pub fn render_all(dir: &std::path::Path) -> Result<(), String> {
    let d = disks::parse(
        r#"{"blockdevices":[
          {"path":"/dev/sda","type":"disk","size":16106127360,"model":"USB stick","serial":"1","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/sda1","type":"part","size":1300000000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
          {"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"Example NVMe SSD","serial":"S64EX","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/nvme0n1p1","type":"part","size":536870912,"fstype":"vfat","label":"EFI","mountpoints":[null]},
                       {"path":"/dev/nvme0n1p2","type":"part","size":511000000000,"fstype":"ext4","label":"old-home","mountpoints":[null]}]}]}"#,
        Some("/dev/sda"),
    )
    .map_err(|e| e.to_string())?;
    let ok = |n: &'static str, d: &str| Check {
        name: n,
        ok: true,
        detail: d.into(),
    };
    let mut a = App::new(
        vec![
            ok("root", "running as root"),
            ok("live ISO", "started from the Simurvan ISO"),
            ok("UEFI", "UEFI firmware"),
            ok("x86_64", "this machine is x86_64"),
            ok("memory", "16012 MiB usable (2 GiB of RAM needed)"),
        ],
        d,
    );
    a.you = [
        "Saman Shirdel".into(),
        "saman".into(),
        "secret".into(),
        "secret".into(),
        "simurvan".into(),
    ];
    a.you_field = 1;
    let zones = vec![
        Zone {
            country: String::new(),
            code: String::new(),
            city: String::new(),
            zone: "UTC".into(),
            aliases: &[],
        },
        Zone {
            country: "Iran".into(),
            code: "IR".into(),
            city: "Tehran".into(),
            zone: "Asia/Tehran".into(),
            aliases: &[],
        },
    ];
    a.set_regions(zones, vec!["us".into(), "uk".into(), "de".into()]);
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let shot = |name: &str, a: &App| {
        // Each screen at the size of the VM's console (160x50, the rail
        // beside the card) and at a small one (100x34, the line above it).
        std::fs::write(
            dir.join(format!("{name}-160x50.txt")),
            render_text(a, 160, 50),
        )
        .map_err(|e| e.to_string())?;
        std::fs::write(dir.join(format!("{name}.txt")), render_text(a, 100, 34))
            .map_err(|e| e.to_string())
    };
    a.medium = Verdict::Checking {
        done: 512 << 20,
        total: 1_300 << 20,
    };
    // Welcome (ADR 0177) as it arrives, the light half way over the bird,
    // and as it stays; then with a USB stick that failed its check, and
    // that one's details. Cell by cell too, at the console of a
    // 1920x1080 screen in simurvan-32 (120x33) and at 80x25, for
    // packaging/console-font/screen.py.
    let cells = |name: &str, a: &App| {
        for (w, h) in [(120, 33), (80, 25)] {
            std::fs::write(
                dir.join(format!("{name}-{w}x{h}.cells")),
                render_cells(a, w, h),
            )
            .map_err(|e| e.to_string())?;
        }
        Ok::<(), String>(())
    };
    for (name, n) in [
        ("0-welcome-start", 0),
        ("0-welcome-wave", simurgh::WAVE_FRAMES / 2),
    ] {
        a.since = n;
        cells(name, &a)?;
    }
    a.since = SINCE_MAX;
    shot("1-simurvan", &a)?;
    cells("1-simurvan", &a)?;
    let checking = a.medium.clone();
    a.medium = Verdict::Bad {
        file: "arch/x86_64/airootfs.sfs".into(),
        detail: "does not match the signed manifest".into(),
    };
    cells("1-simurvan-failed", &a)?;
    a.why = true;
    cells("1-simurvan-failed-details", &a)?;
    a.why = false;
    a.speech = true;
    cells("1-simurvan-speech", &a)?;
    a.speech = false;
    a.medium = checking;
    a.medium = Verdict::Good {
        key: medium::RELEASE_PRIMARY_FPR.into(),
        signer: Signer::Release,
        files: 31,
    };
    a.hardware = sample_report();
    a.hardware_plan = sample_plan();
    a.screen = Screen::Keyboard;
    shot("1-keyboard", &a)?;
    a.screen = Screen::Disk;
    shot("2-disk", &a)?;
    choice_cells(dir, "c-disk-laptop", &a)?;
    a.enter_how();
    a.how = HowStep::Encrypt;
    a.encrypt = 1;
    a.pass = ["simurgh-of-qaf".into(), "simurgh-of-qaf".into()];
    shot("3-how", &a)?;
    a.screen = Screen::You;
    shot("4-you", &a)?;
    a.screen = Screen::Region;
    for c in "iran".chars() {
        let _ = a.key(KeyEvent::new(KeyCode::Char(c), KeyModifiers::NONE));
    }
    shot("5-region", &a)?;
    // The summary says what How chose: encrypted, as above.
    a.plan = Plan::new(&a.disks, a.answers()).ok();
    a.screen = Screen::Summary;
    shot("6-summary", &a)?;
    a.focus = 1;
    a.sure = Some(0);
    shot("6-are-you-sure", &a)?;
    a.sure = None;
    a.screen = Screen::Installing;
    a.step = Some(6);
    a.done_steps = 6;
    a.took = vec![Some(1), Some(2), Some(3), Some(4), Some(1), Some(9)];
    a.took.resize(steps::STEPS.len(), None);
    for d in [
        "$ bash -o pipefail -c zstd -dc --long=27 -- \"$1\" | tar -xvpf - ...",
        "./usr/lib/libc.so.6",
        "./usr/lib/libsystemd.so.0.40.0",
        "./usr/share/icons/hicolor/scalable/apps/simurvan.svg",
        "./usr/bin/hyprland",
    ] {
        a.event(&Event::Detail(d.into()));
    }
    shot("7-installing", &a)?;
    a.details = true;
    shot("7-installing-details", &a)?;
    a.details = false;
    a.screen = Screen::Done;
    a.done_steps = steps::STEPS.len();
    a.outcome = Some(Ok(()));
    a.finished_in = Some(127);
    a.anim = ANIM_FRAMES / 2;
    shot("8-done-moving", &a)?;
    a.anim = ANIM_FRAMES + SETTLE_FRAMES;
    a.closed = Some(Ok(()));
    shot("9-done", &a)?;
    a.recovery = Some("123456-234567-345678-456789-567890-678901-789012-890123".into());
    shot("9-done-recovery-key", &a)?;
    render_choices(dir)
}

/// Disk, How and Summary cell by cell (ADR 0182) for
/// `packaging/console-font/screen.py`, at the console each common screen
/// gets from `console-font` (1366x768 in simurvan-16: 170x48; 1920x1080 in
/// simurvan-24: 160x45; 3840x2160 in simurvan-32: 240x67) and at 80x25:
/// a VM's virtio disk that an earlier install filled (no model, no free
/// space), erased without and with encryption, and the laptop's two disks.
fn choice_cells(dir: &std::path::Path, name: &str, a: &App) -> Result<(), String> {
    for (w, h) in [(170, 48), (160, 45), (240, 67), (80, 25)] {
        std::fs::write(
            dir.join(format!("{name}-{w}x{h}.cells")),
            render_cells(a, w, h),
        )
        .map_err(|e| e.to_string())?;
        std::fs::write(
            dir.join(format!("{name}-{w}x{h}.txt")),
            render_text(a, w, h),
        )
        .map_err(|e| e.to_string())?;
    }
    Ok(())
}

/// A VM's virtio disk that an earlier install filled (no model, a GPT
/// table without free space), its keyboard and time zone, at *Disk*:
/// what Disk, How and Summary are drawn with in [`render_choices`] and
/// their tests.
///
/// # Errors
///
/// Fails when the example lsblk answer does not parse.
fn sample_vm() -> Result<App, String> {
    let vm = disks::parse(
        r#"{"blockdevices":[
          {"path":"/dev/vda","type":"disk","size":32212254720,"model":null,"serial":null,"tran":"virtio","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
           "children":[{"path":"/dev/vda1","type":"part","size":1073741824,"fstype":"vfat","label":null,"mountpoints":[null]},
                       {"path":"/dev/vda2","type":"part","size":31137447936,"fstype":"ext4","label":"simurvan","mountpoints":[null]}]}]}"#,
        None,
    )
    .map_err(|e| e.to_string())?;
    let mut a = App::new(Vec::new(), vm);
    if let Some(d) = a.disks.first_mut() {
        d.table = Some(disks::Table {
            label: "gpt".into(),
            sector: 512,
            gaps: Vec::new(),
            numbers: vec![1, 2],
            reclaim: Vec::new(),
            reclaim_at: Vec::new(),
        });
    }
    a.medium = Verdict::Good {
        key: medium::RELEASE_PRIMARY_FPR.into(),
        signer: Signer::Release,
        files: 31,
    };
    a.set_regions(
        vec![Zone {
            country: "Iran".into(),
            code: "IR".into(),
            city: "Tehran".into(),
            zone: "Asia/Tehran".into(),
            aliases: &[],
        }],
        vec!["us".into()],
    );
    a.since = SINCE_MAX;
    a.screen = Screen::Disk;
    a.you = [
        "Saman Shirdel".into(),
        "saman".into(),
        "secret".into(),
        "secret".into(),
        "saman-simurvan".into(),
    ];
    Ok(a)
}

/// The screens [`choice_cells`] draws, with [`sample_vm`].
fn render_choices(dir: &std::path::Path) -> Result<(), String> {
    let cells = |name: &str, a: &App| choice_cells(dir, name, a);
    let mut a = sample_vm()?;
    cells("c-disk-vm", &a)?;
    a.enter_how();
    cells("c-how-vm", &a)?;
    a.how = HowStep::Encrypt;
    a.encrypt = 0;
    a.plan = Plan::new(&a.disks, a.answers()).ok();
    a.screen = Screen::Summary;
    a.focus = 1;
    cells("c-summary-erase", &a)?;
    a.encrypt = 1;
    a.pass = ["simurgh-of-qaf".into(), "simurgh-of-qaf".into()];
    a.plan = Plan::new(&a.disks, a.answers()).ok();
    a.focus = 0;
    cells("c-summary-encrypted", &a)?;
    Ok(())
}

/// A screen at a size cell by cell, one line each: its glyph, then its
/// colour and its ground as RGB (`--render`'s `.cells` files, which
/// `packaging/console-font/screen.py` draws in the console's own font).
#[allow(
    clippy::many_single_char_names,
    reason = "x and y, w and h, and the frame are the usual names here"
)]
pub fn render_cells(app: &App, w: u16, h: u16) -> String {
    use std::fmt::Write as _;
    let mut t = match Terminal::new(ratatui::backend::TestBackend::new(w, h)) {
        Ok(t) => t,
        Err(e) => return e.to_string(),
    };
    if t.draw(|f| draw(f, app)).is_err() {
        return String::new();
    }
    let mut buf = t.backend().buffer().clone();
    canvas::to_rgb(&mut buf);
    let hex = |c: ratatui::style::Color, or: &str| match c {
        ratatui::style::Color::Rgb(r, g, b) => format!("{r:02X}{g:02X}{b:02X}"),
        _ => or.to_owned(),
    };
    let mut s = format!("{w} {h}\n");
    for cell in buf.content() {
        let sym = cell.symbol();
        let sym = if sym.is_empty() { " " } else { sym };
        let _ = writeln!(
            s,
            "{sym}\t{}\t{}",
            hex(cell.fg, theme::PALETTE[7].1),
            hex(cell.bg, theme::PALETTE[0].1)
        );
    }
    s
}

/// The text of a screen at a size, for tests and [`render_all`].
pub fn render_text(app: &App, w: u16, h: u16) -> String {
    let mut t = match Terminal::new(ratatui::backend::TestBackend::new(w, h)) {
        Ok(t) => t,
        Err(e) => return e.to_string(),
    };
    if t.draw(|f| draw(f, app)).is_err() {
        return String::new();
    }
    let buf = t.backend().buffer().clone();
    let mut s = String::new();
    for y in 0..h {
        for x in 0..w {
            s.push_str(buf[(x, y)].symbol());
        }
        s.push('\n');
    }
    s
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::theme as view_theme;
    use super::view::{STEPPER, stepper_at, thread};
    use super::*;
    use crossterm::event::KeyEventState;
    use std::path::Path;

    fn key(c: KeyCode) -> KeyEvent {
        KeyEvent {
            code: c,
            modifiers: KeyModifiers::NONE,
            kind: KeyEventKind::Press,
            state: KeyEventState::NONE,
        }
    }
    fn typ(app: &mut App, s: &str) {
        for c in s.chars() {
            let _ = app.key(key(KeyCode::Char(c)));
        }
    }
    /// A plan confirmed for the test disk, as the Look screen makes one.
    fn confirmed_plan() -> Option<simurvan_install_core::plan::Confirmed> {
        let d = disks::parse(
            r#"{"blockdevices":[
              {"path":"/dev/vda","type":"disk","size":42949672960,"model":"QEMU HARDDISK","serial":"QM1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],"children":[]}]}"#,
            None,
        )
        .ok()?;
        let answers = simurvan_install_core::answers::Answers {
            disk: "/dev/vda".into(),
            fullname: "Saman Shirdel".into(),
            username: "saman".into(),
            password: "pw".into(),
            ..Default::default()
        };
        let live = tempfile::tempdir().ok()?;
        live_root(live.path());
        Plan::new(&d, answers)
            .ok()?
            .confirm("/dev/vda", live.path())
            .ok()
    }
    /// The test machine's disks: the stick the ISO runs from and `/dev/vda`.
    const APP_DISKS: &str = r#"{"blockdevices":[
              {"path":"/dev/sda","type":"disk","size":16106127360,"model":"USB stick","serial":"1","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
               "children":[{"path":"/dev/sda1","type":"part","size":1000,"fstype":"iso9660","label":"SIMURVAN","mountpoints":["/run/archiso/bootmnt"]}]},
              {"path":"/dev/vda","type":"disk","size":42949672960,"model":"QEMU HARDDISK","serial":"QM1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
               "children":[{"path":"/dev/vda1","type":"part","size":42949672960,"fstype":"ext4","label":"old","mountpoints":[null]}]}]}"#;

    /// [`APP_DISKS`], read again: the same disks.
    fn same_disks() -> Result<Vec<Disk>, String> {
        disks::parse(APP_DISKS, Some("/dev/sda")).map_err(|e| e.to_string())
    }

    /// `t` as a live system's root for the answers' check (audit IC-5):
    /// the time zones the tests choose, and no extra users.
    fn live_root(t: &Path) {
        let zi = t.join("usr/share/zoneinfo");
        for z in ["UTC", "Europe/Berlin", "Asia/Tehran", "Asia/Baghdad"] {
            let f = zi.join(z);
            assert!(
                f.parent()
                    .is_some_and(|d| std::fs::create_dir_all(d).is_ok())
            );
            assert!(std::fs::write(f, "TZif").is_ok());
        }
    }

    fn app(t: &Path) -> App {
        let d = same_disks().unwrap_or_default();
        let ok = |n: &'static str| Check {
            name: n,
            ok: true,
            detail: "fine".into(),
        };
        let mut a = App::new(vec![ok("root"), ok("UEFI")], d);
        a.disks_now = same_disks;
        live_root(t);
        a.live = t.to_path_buf();
        assert!(std::fs::create_dir_all(t.join("Asia")).is_ok());
        assert!(std::fs::write(t.join("Asia/Tehran"), "TZif").is_ok());
        assert!(std::fs::write(t.join("UTC"), "TZif").is_ok());
        a
    }

    fn zones() -> Vec<Zone> {
        let z = |country: &str, code: &str, city: &str, zone: &str| Zone {
            country: country.into(),
            code: code.into(),
            city: city.into(),
            zone: zone.into(),
            aliases: &[],
        };
        vec![
            z("", "", "", "UTC"),
            z("Germany", "DE", "Berlin", "Europe/Berlin"),
            z("Iran", "IR", "Tehran", "Asia/Tehran"),
            z("Iraq", "IQ", "Baghdad", "Asia/Baghdad"),
        ]
    }

    fn ready(t: &Path) -> App {
        let mut a = app(t);
        a.set_regions(zones(), vec!["us".into(), "de".into(), "fr".into()]);
        a
    }

    /// Audit RC-3: two disks of one model and size. The summary and "Are
    /// you sure?" (the last screen before an erase, ADR 0069) name which
    /// one by its device and serial; a disk whose name is its own is named
    /// as before.
    #[test]
    fn two_identical_disks_are_told_apart_before_the_erase() {
        const TWINS: &str = r#"{"blockdevices":[
              {"path":"/dev/vda","type":"disk","size":42949672960,"model":"QEMU HARDDISK","serial":"QM1","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
              {"path":"/dev/vdb","type":"disk","size":42949672960,"model":"QEMU HARDDISK","serial":"QM2","tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#;
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        let answers = Answers {
            disk: "/dev/vdb".into(),
            fullname: "Saman Shirdel".into(),
            username: "saman".into(),
            password: "pw".into(),
            ..Default::default()
        };
        let shown = |a: &App| {
            let mut a2 = App::new(Vec::new(), a.disks.clone());
            a2.plan = a.plan.clone();
            a2.screen = Screen::Summary;
            let summary = render_text(&a2, 120, 50);
            a2.sure = Some(0);
            (summary, render_text(&a2, 120, 50))
        };
        a.disks = disks::parse(TWINS, None).unwrap_or_default();
        a.plan = Plan::new(&a.disks, answers.clone()).ok();
        assert!(a.plan.is_some());
        let (summary, sure) = shown(&a);
        assert!(summary.contains("vdb, serial QM2"), "{summary}");
        assert!(sure.contains("vdb, serial QM2"), "{sure}");
        assert!(!sure.contains("QM1") && !summary.contains("QM1"));
        // Alone, its model and size name it.
        a.disks.retain(|d| d.path == "/dev/vdb");
        a.plan = Plan::new(&a.disks, answers).ok();
        let (summary, sure) = shown(&a);
        assert!(summary.contains("QEMU HARDDISK"), "{summary}");
        assert!(!summary.contains("serial QM2") && !sure.contains("serial QM2"));
    }

    /// Audit IL-12: a keymap table that cannot be read, or one that leaves
    /// no keymap, is a failed check naming the file, not a list of US
    /// English alone; the install cannot start from *Welcome*.
    #[test]
    fn an_unreadable_keymap_table_is_a_failed_check_not_a_short_list() {
        let t = tempfile::tempdir().expect("temp dir");
        let table = t.path().join("kbd-model-map");
        let keymaps = t.path().join("keymaps");
        for map in ["i386/qwerty/us.map.gz", "i386/qwertz/de.map.gz"] {
            let p = keymaps.join(map);
            std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
            std::fs::write(p, "map").expect("map");
        }
        let failed = |a: &App, words: &[&str]| {
            a.checks
                .iter()
                .any(|c| !c.ok && words.iter().all(|w| c.detail.contains(w)))
        };
        let mut a = ready(t.path());
        a.load_keyboards(&table, &keymaps);
        assert!(
            failed(&a, &["kbd-model-map", "No such file"]),
            "{:?}",
            a.checks
        );
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Welcome);
        // A table that names none of the keymaps there: no keyboard.
        std::fs::write(&table, "fr  fr  pc105  -  -\n").expect("table");
        let mut b = ready(t.path());
        b.load_keyboards(&table, &keymaps);
        assert!(
            failed(&b, &["no console keymap", "kbd-model-map"]),
            "{:?}",
            b.checks
        );
        // A table that reads gives its list, and no failed check.
        std::fs::write(&table, "us  us  pc105  -  -\nde  de  pc105  -  -\n").expect("table");
        let mut c = ready(t.path());
        c.load_keyboards(&table, &keymaps);
        assert!(c.checks.iter().all(|c| c.ok), "{:?}", c.checks);
        assert_eq!(c.maps, ["us", "de"]);
    }

    /// Audit IL-12, the same read for the regions: a zone table that cannot
    /// be read is a failed check, not a list of UTC alone.
    #[test]
    fn an_unreadable_zone_table_is_a_failed_check_not_utc_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.load_zones(t.path());
        assert!(
            a.checks.iter().any(|c| !c.ok
                && c.detail.contains("zone1970.tab")
                && c.detail.contains("No such file")),
            "{:?}",
            a.checks
        );
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Welcome);
        // A table that reads, naming a zone that exists: its list.
        std::fs::write(
            t.path().join("zone1970.tab"),
            "# tzdb\nIR\t+3540+05126\tAsia/Tehran\n",
        )
        .expect("table");
        std::fs::create_dir_all(t.path().join("Asia")).expect("dir");
        std::fs::write(t.path().join("Asia/Tehran"), "TZif2").expect("zone");
        let mut b = ready(t.path());
        b.load_zones(t.path());
        assert!(b.checks.iter().all(|c| c.ok), "{:?}", b.checks);
        assert!(
            b.zones.iter().any(|z| z.zone == "Asia/Tehran"),
            "{:?}",
            b.zones
        );
    }

    #[test]
    #[allow(clippy::too_many_lines, reason = "the whole flow, screen by screen")]
    fn the_whole_flow_is_lists_and_a_few_typed_fields() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        assert_eq!(a.disk, 1, "the USB stick is not preselected");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        // The keyboard first, loaded as soon as it is taken.
        assert_eq!(a.screen, Screen::Keyboard);
        let _ = a.key(key(KeyCode::Down));
        assert_eq!(a.keymap(), "de");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.loaded.as_deref(), Some("de"));
        // ADR 0084: no screen of the hardware between: the disk next.
        assert_eq!(a.screen, Screen::Disk);
        // The stick cannot be chosen.
        let _ = a.key(key(KeyCode::Up));
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.error.as_deref().is_some_and(|e| e.contains("ISO runs")));
        let _ = a.key(key(KeyCode::Down));
        let _ = a.key(key(KeyCode::Enter));
        // No free space on this disk: erasing it is the one way, said why.
        assert_eq!(a.screen, Screen::How);
        assert_eq!(a.ways, [Install::Disk]);
        assert!(render_text(&a, 100, 34).contains("Install next to what is there  \u{2014}  "));
        let _ = a.key(key(KeyCode::Enter));
        // Encryption: yes, then the passphrase twice.
        let _ = a.key(key(KeyCode::Down));
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.how, HowStep::Passphrase);
        typ(&mut a, "short");
        let _ = a.key(key(KeyCode::Enter));
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("8 characters"))
        );
        typ(&mut a, "-enough");
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "short-enough");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::You, "{:?}", a.error);
        // The name suggests the user name.
        typ(&mut a, "Saman Shirdel");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.you[1], "saman");
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "pw");
        let _ = a.key(key(KeyCode::Enter));
        // Short: warned once, kept on a second Enter.
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("easy to guess"))
        );
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "px");
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.error.as_deref().is_some_and(|e| e.contains("differ")));
        let _ = a.key(key(KeyCode::Backspace));
        typ(&mut a, "w");
        let _ = a.key(key(KeyCode::Enter));
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Region, "{:?}", a.error);
        // The German keyboard already selected Berlin, offline.
        assert_eq!(a.timezone(), "Europe/Berlin");
        // Typing "iran" puts Tehran first.
        typ(&mut a, "iran");
        assert_eq!(a.timezone(), "Asia/Tehran");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Summary, "{:?}", a.error);
        assert_eq!(a.answers().keymap, "de");
        // Everything chosen, the disk by its name, and what goes.
        let text = render_text(&a, 120, 50);
        for said in [
            "QEMU HARDDISK \u{00B7} 40 GB",
            "Saman Shirdel",
            "saman",
            "Iran \u{2014} Tehran (Asia/Tehran)",
            "passphrase at start-up, recovery key at the end",
            "Linux \u{201c}old\u{201d} 40 GB",
            "Everything on QEMU HARDDISK \u{00B7} 40 GB (vda) will be erased.",
        ] {
            assert!(text.contains(said), "{said} missing:\n{text}");
        }
        assert!(
            !text.contains("/dev/"),
            "no device path on the summary:\n{text}"
        );
        assert!(
            !text.contains("short-enough") && !text.contains("pw "),
            "a secret shown"
        );
        // ADR 0069: Enter alone goes back, never on.
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.screen, Screen::Region);
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Summary);
        // Install Simurvan, then "Are you sure?", which starts on Go back.
        let _ = a.key(key(KeyCode::Right));
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.sure, Some(0));
        assert!(render_text(&a, 120, 50).contains("Are you sure?"));
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!((a.sure, a.screen), (None, Screen::Summary), "Go back");
        let _ = a.key(key(KeyCode::Enter));
        let _ = a.key(key(KeyCode::Right));
        // ADR 0025: the medium is still being checked, so the confirmed
        // install waits for its verdict; a good one starts it.
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert!(a.pending.is_some() && a.screen == Screen::Summary);
        assert!(
            render_text(&a, 120, 50).contains("begins as soon as the USB stick's check is done")
        );
        assert!(
            a.set_medium(Verdict::Checking { done: 1, total: 2 })
                .is_none()
        );
        let c = a.set_medium(Verdict::Good {
            key: "F".repeat(40),
            signer: Signer::Other,
            files: 3,
        });
        assert!(c.is_some(), "not confirmed");
        let Some(c) = c else { return };
        let ans = &c.plan().answers;
        assert_eq!(c.plan().disk.path, "/dev/vda");
        assert_eq!(
            (ans.username.as_str(), ans.fullname.as_str()),
            ("saman", "Saman Shirdel")
        );
        assert_eq!(
            (ans.timezone.as_str(), ans.keymap.as_str()),
            ("Asia/Tehran", "de")
        );
        assert!(ans.encrypt && ans.passphrase == "short-enough");
        assert_eq!(a.screen, Screen::Installing);
    }

    /// Every answer up to the summary, given the way a person gives them:
    /// the disk with the arrows and Enter, words only in the fields.
    fn to_summary_by_keys(t: &Path) -> App {
        let mut a = ready(t);
        let _ = a.set_medium(Verdict::Off);
        // Welcome, the keyboard.
        for _ in 0..2 {
            let _ = a.key(key(KeyCode::Enter));
        }
        // The disk: up to the stick (refused), down to the disk, taken.
        for k in [KeyCode::Up, KeyCode::Enter, KeyCode::Down, KeyCode::Enter] {
            let _ = a.key(key(k));
        }
        // The whole disk, no encryption.
        for k in [KeyCode::Enter, KeyCode::Up, KeyCode::Enter] {
            let _ = a.key(key(k));
        }
        typ(&mut a, "Saman Shirdel");
        let _ = a.key(key(KeyCode::Enter));
        let _ = a.key(key(KeyCode::Enter));
        for _ in 0..2 {
            typ(&mut a, "long-enough");
            let _ = a.key(key(KeyCode::Enter));
        }
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "iran");
        let _ = a.key(key(KeyCode::Enter));
        a
    }

    /// The user name is checked against the live system's accounts (its
    /// `live` root), not the machine the check runs on: an account added
    /// to the test machine (`tests/greeter_shot.sh` adds `saman` beside
    /// `cargo_arch_test.sh` in CI) changed the flow, and a name the live
    /// system uses is refused.
    #[test]
    fn the_user_name_is_checked_against_the_live_systems_accounts() {
        let t = tempfile::tempdir().expect("temp dir");
        assert!(std::fs::create_dir_all(t.path().join("etc")).is_ok());
        assert!(
            std::fs::write(
                t.path().join("etc/passwd"),
                "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000:Saman:/home/saman:/bin/bash\n",
            )
            .is_ok()
        );
        assert!(std::fs::write(t.path().join("etc/group"), "root:x:0:\n").is_ok());
        let mut a = ready(t.path());
        a.screen = Screen::You;
        typ(&mut a, "Saman Shirdel");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.you[1], "saman");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.you_field, 1, "a name the live system uses was taken");
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("saman is a name the system itself uses")),
            "{:?}",
            a.error
        );
        // The same name on a live root without it is free.
        let free = tempfile::tempdir().expect("temp dir");
        let mut b = ready(free.path());
        b.screen = Screen::You;
        typ(&mut b, "Saman Shirdel");
        let _ = b.key(key(KeyCode::Enter));
        let _ = b.key(key(KeyCode::Enter));
        assert_eq!(b.you_field, 2, "{:?}", b.error);
    }

    /// ADR 0069: the disk is chosen and the install confirmed with the
    /// arrows and Enter; no device path is shown to be read or typed back.
    #[test]
    fn the_disk_is_chosen_and_confirmed_with_arrows_and_enter_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        let text = render_text(&a, 120, 50);
        assert!(text.contains("QEMU HARDDISK"), "{text}");
        assert!(!text.contains("/dev/"), "a device path on screen:\n{text}");
        let mut confirmed = None;
        for k in [
            KeyCode::Right,
            KeyCode::Enter,
            KeyCode::Right,
            KeyCode::Enter,
        ] {
            confirmed = confirmed.or(a.key(key(k)));
        }
        assert!(confirmed.is_some(), "not confirmed: {:?}", a.error);
        assert!(confirmed.is_some_and(|c| c.plan().disk.path == "/dev/vda"));
        assert_eq!(a.screen, Screen::Installing);
    }

    /// The summary's install button and its question, by keys.
    fn press_install(a: &mut App) -> Option<simurvan_install_core::plan::Confirmed> {
        let mut confirmed = None;
        for k in [
            KeyCode::Right,
            KeyCode::Enter,
            KeyCode::Right,
            KeyCode::Enter,
        ] {
            confirmed = confirmed.or(a.key(key(k)));
        }
        confirmed
    }

    /// Audit IC-1, ADR 0069 decision 4: the disks are read again at the
    /// second Enter, not taken from when the installer started; another
    /// disk under the path shown (a USB disk swapped for another) starts
    /// nothing, the summary is not left, and the next one shows the disk
    /// as it is now.
    #[test]
    fn another_disk_under_the_path_shown_starts_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        a.disks_now = || {
            disks::parse(
                &APP_DISKS.replace(
                    r#""model":"QEMU HARDDISK","serial":"QM1""#,
                    r#""model":"Backup Plus","serial":"NA9X""#,
                ),
                Some("/dev/sda"),
            )
            .map_err(|e| e.to_string())
        };
        assert!(
            press_install(&mut a).is_none(),
            "a swapped disk was confirmed"
        );
        assert_eq!(a.screen, Screen::Summary);
        let e = a.error.clone().unwrap_or_default();
        assert!(
            e.contains("/dev/vda is now another disk")
                && e.contains("Backup Plus")
                && e.contains("Nothing was changed"),
            "{e}"
        );
        // The disk read again is the one the next summary is made from.
        assert_eq!(a.disks[a.disk].model.as_deref(), Some("Backup Plus"));
        // Unplugged altogether: nothing starts either.
        let mut a = to_summary_by_keys(t.path());
        a.disks_now = || {
            disks::parse(APP_DISKS, Some("/dev/sda"))
                .map(|d| d.into_iter().filter(|d| d.path != "/dev/vda").collect())
                .map_err(|e| e.to_string())
        };
        assert!(press_install(&mut a).is_none());
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("no longer on this machine")),
            "{:?}",
            a.error
        );
        // The disks cannot be read: nothing starts.
        let mut a = to_summary_by_keys(t.path());
        a.disks_now = || Err("lsblk: failed".into());
        assert!(press_install(&mut a).is_none());
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("cannot be read again")),
            "{:?}",
            a.error
        );
    }

    /// Audit IC-1: the same disk read again confirms; a disk that is the
    /// same but whose partitions changed since the summary is a changed
    /// plan (ADR 0069 decision 4), never confirmed as shown.
    #[test]
    fn the_same_disk_read_again_confirms_and_a_changed_one_does_not() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        let c = press_install(&mut a);
        assert!(
            c.is_some_and(|c| c.plan().disk.serial.as_deref() == Some("QM1")),
            "{:?}",
            a.error
        );
        let mut a = to_summary_by_keys(t.path());
        a.disks_now = || {
            disks::parse(
                &APP_DISKS.replace(r#""label":"old""#, r#""label":"new""#),
                Some("/dev/sda"),
            )
            .map_err(|e| e.to_string())
        };
        assert!(press_install(&mut a).is_none());
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("the plan changed")),
            "{:?}",
            a.error
        );
    }

    /// ADR 0069: nothing starts but the summary's install button and then
    /// the question's: not a typed path, not Enter alone, not the first
    /// question alone, and not a plan changed after it was shown.
    #[test]
    fn the_install_starts_only_from_the_summary_and_its_second_question() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        typ(&mut a, "/dev/vda");
        assert!(
            a.key(key(KeyCode::Enter)).is_none(),
            "a typed path started it"
        );
        assert_ne!(a.screen, Screen::Installing);
        let mut a = to_summary_by_keys(t.path());
        for _ in 0..6 {
            assert!(
                a.key(key(KeyCode::Enter)).is_none(),
                "Enter alone started it"
            );
        }
        let mut a = to_summary_by_keys(t.path());
        for k in [KeyCode::Right, KeyCode::Enter, KeyCode::Enter] {
            assert!(
                a.key(key(k)).is_none(),
                "the first question alone started it"
            );
        }
        assert_ne!(a.screen, Screen::Installing);
        let mut a = to_summary_by_keys(t.path());
        for k in [KeyCode::Right, KeyCode::Enter, KeyCode::Right] {
            let _ = a.key(key(k));
        }
        a.you[4] = "elsewhere".into();
        assert!(
            a.key(key(KeyCode::Enter)).is_none(),
            "a changed plan started"
        );
        assert_ne!(a.screen, Screen::Installing);
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("the plan changed")),
            "{:?}",
            a.error
        );
    }

    /// ADR 0069: what the hardware table adds (package names, kernel
    /// options, the table's rows) is in the install log, not on the screen,
    /// where *This computer* says how each part works, in words.
    #[test]
    fn what_the_hardware_table_adds_goes_to_the_log_not_the_screen() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        a.set_hardware(sample_report());
        a.hardware_plan = sample_plan();
        let text = render_text(&a, 120, 50);
        // ADR 0084: what does not stop the install is one calm line on the
        // summary, Wi-Fi first (the install may want the network).
        assert!(
            text.contains("Wi-Fi will not work until that firmware is installed"),
            "{text}"
        );
        let row = text
            .lines()
            .find(|l| l.contains("Wi-Fi will not work"))
            .expect("the note");
        assert!(
            row.contains("use a cable for the install."),
            "one line: {row}"
        );
        // A shorter note says how many more the log keeps.
        a.hardware = Report::parse(concat!(
            "note\twifi\tno firmware\tuse a cable\n",
            "note\tbluetooth\tno firmware\tpair later\n",
        ));
        let text = render_text(&a, 120, 50);
        assert!(
            text.contains("Use a cable (one more note is in the install log)."),
            "{text}"
        );
        for technical in [
            "intel-media-driver",
            "nvidia-turing-and-newer",
            "nvidia_drm",
            "ADR",
            "iwlwifi",
        ] {
            assert!(!text.contains(technical), "{technical} on screen:\n{text}");
        }
        a.medium = Verdict::Checking { done: 0, total: 0 };
        let path = t.path().join("install.log");
        let mut log = InstallLog::new(&path);
        log_begins(&a, &mut log);
        let written = std::fs::read_to_string(&path).expect("log");
        assert!(
            written.contains("hardware: intel-gpu: intel-media-driver, vulkan-intel"),
            "{written}"
        );
        assert!(
            written.contains("hardware: nvidia-turing-and-newer: pending"),
            "{written}"
        );
        assert!(
            written.contains("the USB stick: checking the install medium"),
            "{written}"
        );
    }

    #[test]
    fn a_keyboard_that_cannot_unlock_the_disk_preselects_no_encryption() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        a.disk = 1;
        a.set_hardware(sample_report());
        assert_eq!(a.encrypt, 1);
        let mut r = sample_report().render();
        r.push_str("note\tencryption\tthe keyboard needs apple_bce, which the kernel does not include\tan encrypted disk could not be unlocked with this keyboard: install without encryption, or use a USB keyboard\n");
        a.set_hardware(Report::parse(&r));
        assert_eq!(a.encrypt, 0);
        a.enter_how();
        a.how = HowStep::Encrypt;
        let text = render_text(&a, 120, 40);
        assert!(
            text.contains("No is preselected: the keyboard needs apple_bce"),
            "{text}"
        );
        assert!(!text.contains("Yes is preselected"));
        assert!(!a.answers().encrypt);
    }

    /// The app on *Summary* with "Are you sure?" open on its install
    /// button: one Enter confirms.
    fn at_sure(t: &Path) -> App {
        let mut a = app(t);
        a.set_regions(zones(), vec!["us".into()]);
        a.you = [
            "Saman".into(),
            "saman".into(),
            "pw".into(),
            "pw".into(),
            "simurvan".into(),
        ];
        // Encrypted, as the installer starts (audit IC-5: the answers are
        // checked at the confirmation, so they must pass for the medium's
        // verdict to be what decides).
        a.pass = [
            "correct horse battery".into(),
            "correct horse battery".into(),
        ];
        a.disk = 1;
        a.enter_how();
        a.plan = Plan::new(&a.disks, a.answers()).ok();
        a.screen = Screen::Summary;
        a.focus = 1;
        a.sure = Some(1);
        a
    }

    #[test]
    fn a_medium_that_did_not_prove_itself_never_starts_the_install() {
        let t = tempfile::tempdir().expect("temp dir");
        let bad = Verdict::Bad {
            file: medium::root_image(simurvan_system::Arch::X86_64),
            detail: "is not as built (its SHA-256 differs)".into(),
        };
        // Bad before Enter: refused, with the file named.
        let mut a = at_sure(t.path());
        assert!(a.set_medium(bad.clone()).is_none());
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.screen, Screen::Summary);
        assert!(a.pending.is_none());
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("airootfs.sfs"))
        );
        assert!(render_text(&a, 100, 40).contains("Write the ISO to the stick again"));
        // Bad after Enter: the waiting install is dropped.
        let mut a = at_sure(t.path());
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert!(a.pending.is_some());
        assert!(a.set_medium(bad).is_none());
        assert!(a.pending.is_none() && a.screen == Screen::Summary);
        assert!(a.error.is_some());
        // Unavailable: the same.
        let mut a = at_sure(t.path());
        let _ = a.set_medium(Verdict::Unavailable { detail: "x".into() });
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert!(a.pending.is_none() && a.screen == Screen::Summary);
        // A key other than Enter takes a waiting install back.
        let mut a = at_sure(t.path());
        assert!(a.key(key(KeyCode::Enter)).is_none());
        let _ = a.key(key(KeyCode::Esc));
        assert!(a.pending.is_none() && a.screen == Screen::Summary);
        assert!(a.set_medium(Verdict::Off).is_none(), "nothing was waiting");
        // Good, or off by the command line: Enter starts at once.
        for v in [
            Verdict::Off,
            Verdict::Good {
                key: "F".repeat(40),
                signer: Signer::Other,
                files: 1,
            },
        ] {
            let mut a = at_sure(t.path());
            let _ = a.set_medium(v);
            assert!(a.key(key(KeyCode::Enter)).is_some());
            assert_eq!(a.screen, Screen::Installing);
        }
    }

    #[test]
    fn the_first_screen_shows_the_medium_check() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        // ADR 0177: a check still running says nothing on Welcome.
        let _ = a.set_medium(Verdict::Checking { done: 1, total: 4 });
        let text = render_text(&a, 100, 34);
        assert!(text.contains(view::CONTINUE), "{text}");
        assert!(!text.contains("USB stick"), "{text}");
        let _ = a.set_medium(Verdict::Good {
            key: "AB".repeat(20),
            signer: Signer::Other,
            files: 9,
        });
        // ADR 0146: another key than the release key is said on the screen,
        // in one line (ADR 0177), and in full behind D.
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("The USB stick is not signed by Simurvan's release key \u{2014} press  D  for details"),
            "{text}"
        );
        let _ = a.key(key(KeyCode::Char('d')));
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("intact, but not signed by Simurvan's release key"),
            "{text}"
        );
        // ADR 0069: the file count and the signing key are in the log.
        assert!(
            !text.contains("ABABABAB") && !text.contains("9 files"),
            "{text}"
        );
        let path = t.path().join("install.log");
        let mut log = InstallLog::new(&path);
        log_begins(&a, &mut log);
        let written = std::fs::read_to_string(&path).expect("log");
        assert!(
            written.contains(&format!(
                "as built: 9 files, but signed by {}, which is not Simurvan's release key",
                "AB".repeat(20)
            )),
            "{written}"
        );
    }

    #[test]
    fn the_release_key_and_another_key_look_different_on_every_screen_that_shows_the_medium() {
        let t = tempfile::tempdir().expect("temp dir");
        let release = Verdict::Good {
            key: medium::RELEASE_PRIMARY_FPR.into(),
            signer: Signer::Release,
            files: 9,
        };
        let other = Verdict::Good {
            key: "AB".repeat(20),
            signer: Signer::Other,
            files: 9,
        };
        // Welcome (ADR 0177): the release key says nothing, not even with
        // D pressed; another key is one amber line, with its details.
        let mut a = app(t.path());
        let _ = a.set_medium(release.clone());
        for why in [false, true] {
            a.why = why;
            let text = render_text(&a, 100, 34);
            assert!(!text.contains("USB stick"), "{text}");
            assert!(!text.contains("8D349A10"), "{text}");
        }
        a.why = false;
        let _ = a.set_medium(other.clone());
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("not signed by Simurvan's release key"),
            "{text}"
        );
        assert!(!text.contains("and signed by"), "{text}");
        assert_eq!(
            view::concerns(&a),
            [(
                "The USB stick is not signed by Simurvan's release key",
                view_theme::AMBER
            )]
        );
        a.why = true;
        let text = render_text(&a, 100, 34);
        assert!(text.contains("development build"), "{text}");
        assert!(
            !text.contains("ABABABAB") && !text.contains("and signed by"),
            "{text}"
        );
        // On the summary, where Enter begins the install: another key is
        // said there too; the release key leaves the screen as it was.
        let mut a = at_sure(t.path());
        let _ = a.set_medium(other);
        let text = render_text(&a, 120, 50);
        assert!(
            text.contains("not signed by Simurvan's release key"),
            "{text}"
        );
        let mut a = at_sure(t.path());
        let _ = a.set_medium(release);
        let text = render_text(&a, 120, 50);
        assert!(!text.contains("USB stick"), "{text}");
    }

    #[test]
    fn free_space_is_offered_first_when_the_disk_has_room() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.disks[1].table = disks::parse_table(
            r#"{"partitiontable":{"label":"gpt","firstlba":34,"lastlba":83886046,"sectorsize":512,"partitions":[{"node":"/dev/vda1","start":2048,"size":20971520,"name":"OtherOS"}]}}"#,
            "/dev/vda",
        )
        .ok();
        a.screen = Screen::Disk;
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.ways, [Install::Free, Install::Disk]);
        assert!(render_text(&a, 100, 34).contains("Every partition already on the disk is kept."));
        // Esc walks back one step at a time.
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.how, HowStep::Encrypt);
        let _ = a.key(key(KeyCode::Esc));
        assert_eq!(a.how, HowStep::Way);
        let _ = a.key(key(KeyCode::Esc));
        assert_eq!(a.screen, Screen::Disk);
    }

    #[test]
    fn a_search_that_matches_nothing_cannot_be_taken() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Region;
        typ(&mut a, "atlantis");
        let _ = a.key(key(KeyCode::Enter));
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("nothing matches"))
        );
        assert_eq!(a.screen, Screen::Region);
        for _ in 0..8 {
            let _ = a.key(key(KeyCode::Backspace));
        }
        typ(&mut a, "ira");
        assert_eq!(a.zone.shown.len(), 2, "Iran and Iraq");
        let _ = a.key(key(KeyCode::Down));
        assert_eq!(a.timezone(), "Asia/Baghdad");
    }

    #[test]
    fn done_moves_the_name_then_waits_for_enter() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = 3;
        assert!(!render_text(&a, 100, 34).contains("Simurvan installed"));
        let _ = a.key(key(KeyCode::Char('x')));
        assert!(a.settled() && !a.quit, "a key skips the animation only");
        let text = render_text(&a, 100, 34);
        assert!(text.contains("Simurvan installed in") && text.contains("███"));
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.quit);
    }

    #[test]
    fn the_thread_names_every_step_where_it_fits() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::How;
        let wide = render_text(&a, 160, 50);
        // Above the card, every step by its name (ADR 0084).
        let card = wide
            .lines()
            .position(|l| l.contains('\u{256D}'))
            .expect("the card's top corner");
        for n in STEPPER {
            let above = wide.lines().take(card).any(|l| l.contains(n));
            assert!(above, "{n} not on the thread\n{wide}");
        }
        assert!(!wide.contains("Computer "), "{wide}");
        // Small screens: the current step alone, under its mark.
        let small = render_text(&a, 80, 25);
        assert!(small.contains("How"), "{small}");
        assert!(!small.contains("Keyboard"), "{small}");
    }

    fn line_text(l: &ratatui::text::Line<'_>) -> String {
        l.spans.iter().map(|s| s.content.as_ref()).collect()
    }

    #[test]
    fn the_thread_is_gold_to_where_the_install_is() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::How;
        let lines = thread(&a, 92);
        let marks = line_text(&lines[0]);
        // Three steps done, How lit, four to come.
        assert_eq!(marks.matches('\u{25CF}').count(), 3, "{marks}");
        assert_eq!(marks.matches('\u{25C6}').count(), 1, "{marks}");
        assert_eq!(marks.matches('\u{25CB}').count(), 4, "{marks}");
        let lit = marks.find('\u{25C6}').expect("the current mark");
        assert!(!marks[..lit].contains('\u{2500}'), "gold up to it: {marks}");
        assert!(!marks[lit..].contains('\u{2501}'), "not beyond it: {marks}");
        // As the screen comes, the gold reaches it from the last step.
        a.came_from = Screen::Disk;
        a.since = 0;
        let growing = line_text(&thread(&a, 92)[0]);
        assert!(!growing.contains('\u{25C6}'), "not there yet: {growing}");
        a.since = 30;
        assert_eq!(line_text(&thread(&a, 92)[0]), marks);
        // Done: every step done, nothing still to come.
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        let done = line_text(&thread(&a, 92)[0]);
        assert!(
            !done.contains('\u{25CB}') && !done.contains('\u{2500}'),
            "{done}"
        );
    }

    #[test]
    fn enter_shows_and_hides_what_each_step_is_doing() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Installing;
        a.event(&Event::Start(0, steps::STEPS[0]));
        a.event(&Event::Done(0));
        a.event(&Event::Start(6, steps::STEPS[6]));
        for d in ["$ tar -xvpf -", "./usr/bin/one", "./usr/bin/two"] {
            a.event(&Event::Detail(d.into()));
        }
        // Closed: the stage in words; no command, file or count (ADR 0069).
        let text = render_text(&a, 100, 34);
        assert!(text.contains("Copying the system"), "{text}");
        for technical in ["Details", "$ tar", "./usr/bin/two", "2 files"] {
            assert!(!text.contains(technical), "{technical} on screen:\n{text}");
        }
        assert!(text.contains("Enter  show the details"), "{text}");
        // Enter opens every line, commands too; Enter again closes it.
        assert!(a.key(key(KeyCode::Enter)).is_none());
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("Details") && text.contains("$ tar -xvpf -"),
            "{text}"
        );
        assert!(text.contains("./usr/bin/one") && text.contains("Enter  hide the details"));
        // Every stage is still on screen.
        for (s, _) in super::view::STAGES {
            assert!(text.contains(s), "{s} missing:\n{text}");
        }
        let _ = a.key(key(KeyCode::Enter));
        assert!(!a.details && !render_text(&a, 100, 34).contains("Details"));
        assert!(!a.quit, "Enter while installing never leaves");
    }

    #[test]
    fn the_details_keep_the_newest_lines_and_a_new_step_starts_clean() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Installing;
        a.event(&Event::Start(6, steps::STEPS[6]));
        for i in 0..(LOG_KEEP + 50) {
            a.event(&Event::Detail(format!("./f{i}")));
        }
        assert_eq!(a.log.len(), LOG_KEEP);
        assert_eq!(a.log.back().map(String::as_str), Some("./f449"));
        assert_eq!(a.step_files, LOG_KEEP + 50);
        a.event(&Event::Done(6));
        a.event(&Event::Start(7, steps::STEPS[7]));
        assert_eq!(a.step_files, 0);
        // The new step has shown nothing yet: no line from the last one.
        assert!(!render_text(&a, 100, 34).contains("./f449"));
    }

    #[test]
    fn a_stopped_install_shows_its_last_lines() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.event(&Event::Start(6, steps::STEPS[6]));
        a.event(&Event::Detail("$ pacstrap -K /mnt base".into()));
        a.event(&Event::Detail(
            "error: failed to commit transaction (no space)".into(),
        ));
        a.outcome = Some(Err("Install the base system: no space".into()));
        a.screen = Screen::Done;
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("The install stopped.") && text.contains("Details"),
            "{text}"
        );
        assert!(
            text.contains("Press Enter to leave the installer."),
            "{text}"
        );
        assert!(text.contains("failed to commit transaction"), "{text}");
    }

    #[test]
    fn a_stopped_install_says_what_changed() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.step = Some(0);
        assert!(a.what_changed().starts_with("Nothing"));
        a.step = Some(6);
        assert!(a.what_changed().contains("erased"));
    }

    #[test]
    fn a_stop_in_the_hardware_report_holds_the_install_back() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.hardware = Report::parse(concat!(
            "ok\tfirmware\tUEFI\n",
            "stop\tsecure boot\ton\tturn Secure Boot off in the firmware settings\n",
            "stop\tdisk /dev/vda\tthe disk reports that it is failing\tinstall to another disk\n",
        ));
        // ADR 0084, 0177: what stops any install is one clay line on
        // Welcome, where Enter would begin it; Enter does not, and opens
        // what stops it.
        let text = render_text(&a, 100, 34);
        assert!(
            text.contains("This computer is not ready for Simurvan \u{2014} press  D  for details"),
            "{text}"
        );
        assert!(!text.contains("turn Secure Boot off"), "{text}");
        assert!(!text.contains("/dev/"), "{text}");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Welcome, "Secure Boot on stops here");
        assert!(a.why, "Enter opens the details");
        let text = render_text(&a, 100, 34);
        assert!(text.contains("\u{2022}  Secure Boot"), "{text}");
        assert!(text.contains("turn Secure Boot off"), "{text}");
        assert!(!text.contains("/dev/"), "{text}");
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("secure boot stops the install"))
        );
        // Turned off (the report is gathered again at the next start): the
        // failing disk still refuses itself on *Disk*, by its name.
        a.hardware.items.retain(|i| i.what != "secure boot");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Keyboard);
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Disk);
        let text = render_text(&a, 100, 40);
        assert!(
            text.contains("the disk reports that it is failing"),
            "{text}"
        );
        assert!(!text.contains("/dev/"), "{text}");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Disk);
        assert!(
            a.error.as_deref().is_some_and(|e| e.contains(
                "QEMU HARDDISK \u{00B7} 40 GB cannot be used: the disk reports that it is failing"
            )),
            "{:?}",
            a.error
        );
        // Back: the disk, the keyboard, Welcome; no screen between.
        let _ = a.key(key(KeyCode::Esc));
        assert_eq!(a.screen, Screen::Keyboard);
        let _ = a.key(key(KeyCode::Esc));
        assert_eq!(a.screen, Screen::Welcome);
    }

    /// ADR 0310, Greptile on #367: one rule says whether a disk is taken.
    /// For every disk and every report (none, the disk failing, the stick
    /// failing too), Enter on *Disk* goes on exactly when [`refusal`] finds
    /// nothing, and otherwise says its words; `--disks` prints the same.
    #[test]
    fn the_disk_screen_and_the_disks_list_read_one_refusal() {
        let t = tempfile::tempdir().expect("temp dir");
        let reports = [
            "ok\tfirmware\tUEFI\n",
            "stop\tdisk /dev/vda\tthe disk reports that it is failing\tinstall to another disk\n",
            "stop\tdisk /dev/vda\tfailing\tanother disk\nstop\tdisk /dev/sdb\tfailing\tanother disk\n",
        ];
        let mut seen = (0, 0, 0);
        for r in reports {
            let mut a = ready(t.path());
            a.hardware = Report::parse(r);
            for i in 0..a.disks.len() {
                a.screen = Screen::Disk;
                a.disk = i;
                a.error = None;
                let d = a.disks[i].clone();
                let rule =
                    refusal(&d, &a.hardware).map(|w| (matches!(w, Refusal::Disk(_)), w.words()));
                let _ = a.key(key(KeyCode::Enter));
                match rule {
                    None => {
                        seen.0 += 1;
                        assert_eq!(a.screen, Screen::How, "{} with {r:?}", d.path);
                    }
                    Some((own, words)) => {
                        if own {
                            seen.1 += 1;
                        } else {
                            seen.2 += 1;
                        }
                        assert_eq!(a.screen, Screen::Disk, "{} with {r:?}", d.path);
                        assert_eq!(
                            a.error.as_deref(),
                            Some(
                                format!("{} cannot be used: {words}", disk_map::title(&d)).as_str()
                            )
                        );
                    }
                }
            }
        }
        // Each kind was met at least once: the rule was really tried.
        assert!(seen.0 > 0 && seen.1 > 0 && seen.2 > 0, "{seen:?}");
    }

    #[test]
    fn a_keyboard_that_cannot_be_loaded_is_not_taken() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.loadkeys = |m| Err(format!("{m}: no such keymap"));
        a.screen = Screen::Keyboard;
        typ(&mut a, "fr");
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Keyboard);
        assert_eq!(a.loaded, None);
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("keyboard fr could not be loaded")),
            "{:?}",
            a.error
        );
    }

    #[test]
    fn done_asks_for_the_stick_only_once_the_disk_is_let_go_of() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        a.closed = Some(Ok(()));
        let text = render_text(&a, 160, 50);
        assert!(text.contains("Remove the USB stick"), "{text}");
        a.closed = Some(Err("umount: /mnt: target is busy".into()));
        let text = render_text(&a, 160, 50);
        assert!(!text.contains("Remove the USB stick"), "{text}");
        assert!(text.contains("Leave the USB stick in"), "{text}");
        assert!(text.contains("target is busy"), "{text}");
    }

    /// The computer card names each part in words and keeps a long finding
    /// in its own column: a wrapped line starts under the text it continues,
    /// never at the card's edge under the marks.
    #[test]
    fn what_stops_the_install_names_parts_in_words_and_wraps_under_its_text() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.hardware = Report::parse(concat!(
            "stop\tsecure boot\ton, and the firmware enforces it for every loader it boots\tturn Secure Boot off in the firmware settings, then start the installer again from the USB stick\n",
            "stop\tfirmware\tlegacy BIOS\tstart the computer in UEFI mode\n",
        ));
        a.why = true;
        let text = render_text(&a, 100, 40);
        for label in ["Secure Boot", "Firmware"] {
            assert!(text.contains(label), "{label}\n{text}");
        }
        assert!(!text.contains("Secure boot"), "{text}");
        let rows: Vec<&str> = text.lines().collect();
        let first = rows
            .iter()
            .position(|r| r.contains("on, and the firmware"))
            .expect("the Secure Boot row");
        let at = |row: &str, byte: usize| row[..byte].chars().count();
        let column = at(
            rows[first],
            rows[first]
                .find("on, and the firmware")
                .expect("its finding"),
        );
        // Welcome has no card (ADR 0177): a wrapped line starts under its
        // text, not under the mark.
        let next = rows[first + 1];
        let mark = at(rows[first], rows[first].find('\u{2022}').expect("its mark"));
        let starts = next
            .chars()
            .enumerate()
            .skip(mark + 1)
            .find(|&(_, c)| !c.is_whitespace())
            .map(|(i, _)| i)
            .expect("a continued line");
        assert!(
            starts >= column,
            "wrapped to the edge:\n{}\n{next}",
            rows[first]
        );
    }

    /// A card holds what it says and no more: below the last line the card
    /// ends, it does not stretch an empty slab to the foot of the screen.
    #[test]
    fn a_card_is_as_tall_as_what_it_says() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::You;
        let text = render_text(&a, 160, 50);
        let rows: Vec<&str> = text.lines().collect();
        let last = rows
            .iter()
            .rposition(|r| r.contains("Your name as the login screen shows it."))
            .expect("the last row");
        let bottom = rows
            .iter()
            .rposition(|r| r.contains('\u{2570}'))
            .expect("the card's bottom edge");
        assert!(bottom <= last + 2, "{last} {bottom}\n{text}");
    }

    /// The cells of a screen as drawn, for tests that read colours.
    fn cells(app: &App, w: u16, h: u16) -> ratatui::buffer::Buffer {
        let mut t = Terminal::new(ratatui::backend::TestBackend::new(w, h)).expect("terminal");
        t.draw(|f| draw(f, app)).expect("draw");
        t.backend().buffer().clone()
    }

    /// The Linux console paints a background only from its first eight
    /// slots: asked for slot 8 or above it paints that slot less eight.
    /// So every background the installer draws is one of slots 0 to 7, or
    /// the card turns to night and an unfocused button to turquoise, which
    /// reads as the one chosen.
    #[test]
    fn every_background_is_a_slot_the_console_can_paint() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.hardware = sample_report();
        a.ways = vec![Install::Disk];
        a.you = [
            "Saman Shirdel".into(),
            "saman".into(),
            "secret".into(),
            "secret".into(),
            "simurvan".into(),
        ];
        let mut shown = Vec::new();
        for s in [
            Screen::Welcome,
            Screen::Keyboard,
            Screen::Disk,
            Screen::How,
            Screen::You,
            Screen::Region,
            Screen::Summary,
            Screen::Installing,
            Screen::Done,
        ] {
            a.screen = s;
            shown.push((format!("{s:?}"), cells(&a, 160, 50)));
        }
        a.plan = Plan::new(&a.disks, a.answers()).ok();
        assert!(a.plan.is_some(), "a plan for the summary");
        a.screen = Screen::Summary;
        shown.push(("Summary".into(), cells(&a, 160, 50)));
        a.sure = Some(0);
        shown.push(("Are you sure?".into(), cells(&a, 160, 50)));
        for (name, buf) in shown {
            for cell in buf.content() {
                if let ratatui::style::Color::Indexed(n) = cell.bg {
                    assert!(
                        n < 8,
                        "{name}: background slot {n} under {:?}",
                        cell.symbol()
                    );
                }
            }
        }
    }

    /// What the hardware report puts on a screen is what a person reads,
    /// not what the kernel calls it: no module names, no PCI ids. The
    /// report's own words go to the install log.
    #[test]
    fn the_hardware_on_screen_says_no_module_names_or_pci_ids() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        a.hardware = Report::parse(concat!(
            "note\tgpu\tvirtual GPU without 3D ([1234:1111])\t\n",
            "ok\tkeyboard\tatkbd i8042\n",
        ));
        let text = render_text(&a, 160, 50);
        for technical in ["atkbd", "i8042", "[1234:1111]", "()"] {
            assert!(!text.contains(technical), "{technical} on screen:\n{text}");
        }
        assert!(text.contains("Graphics: virtual GPU without 3D"), "{text}");
        a.screen = Screen::Welcome;
        a.hardware = Report::parse("stop\tgpu\tsomething ([1234:1111]) atkbd\tremove it\n");
        // Welcome says the stop in one line; its details are behind D.
        let text = render_text(&a, 160, 50);
        assert!(
            text.contains("not ready for Simurvan") && !text.contains("Graphics"),
            "{text}"
        );
        let _ = a.key(key(KeyCode::Char('d')));
        let text = render_text(&a, 160, 50);
        assert!(
            text.contains("Graphics") && !text.contains("[1234:1111]"),
            "{text}"
        );
        let log = t.path().join("install.log");
        let mut l = InstallLog::new(&log);
        a.hardware = Report::parse(
            "ok\tgpu\tvirtual GPU without 3D ([1234:1111])\nok\tkeyboard\tatkbd i8042\n",
        );
        log_begins(&a, &mut l);
        let written = std::fs::read_to_string(&log).expect("log");
        assert!(written.contains("atkbd i8042"), "{written}");
        assert!(written.contains("[1234:1111]"), "{written}");
    }

    /// A network's signal is four thin bars, the lit ones in saffron: not a
    /// slab of full blocks in the row's text colour.
    #[test]
    fn wifi_signal_is_lit_bars_not_a_slab() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.wifi = Some(WifiState {
            station: Some("wlan0".into()),
            nets: vec![wifi::Net {
                path: "/net/1".into(),
                name: "Simurvan-AP".into(),
                kind: "psk".into(),
                dbm: -70,
                connected: false,
                known: false,
            }],
            ..WifiState::default()
        });
        a.screen = Screen::Wifi;
        let buf = cells(&a, 120, 40);
        let text = render_text(&a, 120, 40);
        let y = text
            .lines()
            .position(|l| l.contains("Simurvan-AP"))
            .expect("the network's row");
        let row = text.lines().nth(y).unwrap_or_default();
        assert!(!row.contains('\u{2588}'), "{text}");
        let y = u16::try_from(y).expect("a row");
        let lit: Vec<_> = (0..120)
            .map(|x| &buf[(x, y)])
            .filter(|c| c.symbol() == "\u{258C}")
            .map(|c| c.fg)
            .collect();
        assert_eq!(lit.len(), 4, "{text}");
        assert_eq!(lit.iter().filter(|c| **c == view_theme::SAFFRON).count(), 2);
    }

    /// Cells of the Simurgh on a screen: quadrants and blocks in its gold
    /// or the outline's hairline.
    fn bird_cells(buf: &ratatui::buffer::Buffer) -> usize {
        use view_theme::{EMBER, GILT, HAIRLINE, LINEN, SAFFRON};
        buf.content()
            .iter()
            .filter(|c| {
                ('\u{2580}'..='\u{259F}').contains(&c.symbol().chars().next().unwrap_or(' '))
                    && [SAFFRON, GILT, EMBER, HAIRLINE, LINEN].contains(&c.fg)
                    && c.bg == view_theme::NIGHT
            })
            .count()
    }

    /// ADR 0084: the Simurgh is at the top of every screen of the
    /// journey, more of its thirty birds home with each step.
    #[test]
    fn the_simurgh_gathers_on_every_screen() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = to_summary_by_keys(t.path());
        let gold = |buf: &ratatui::buffer::Buffer| {
            buf.content()
                .iter()
                .filter(|c| {
                    [view_theme::SAFFRON, view_theme::GILT, view_theme::LINEN].contains(&c.fg)
                        && ('\u{2580}'..='\u{259F}')
                            .contains(&c.symbol().chars().next().unwrap_or(' '))
                })
                .count()
        };
        let mut seen = Vec::new();
        for s in [
            Screen::Welcome,
            Screen::Keyboard,
            Screen::Disk,
            Screen::How,
            Screen::You,
            Screen::Region,
            Screen::Summary,
            Screen::Installing,
            Screen::Done,
        ] {
            a.screen = s;
            a.outcome = (s == Screen::Done).then_some(Ok(()));
            a.anim = ANIM_FRAMES + SETTLE_FRAMES;
            for (w, h, least) in [(160, 50, 60), (100, 37, 12)] {
                let buf = cells(&a, w, h);
                assert!(
                    bird_cells(&buf) > least,
                    "{s:?} {w}x{h}: no Simurgh\n{}",
                    render_text(&a, w, h)
                );
            }
            seen.push((s, view::gathered(&a).0));
        }
        let homes: Vec<usize> = seen.iter().map(|(_, n)| *n).collect();
        assert!(homes.windows(2).all(|w| w[0] <= w[1]), "{seen:?}");
        assert_eq!(homes.first(), Some(&2));
        assert_eq!(homes.last(), Some(&30), "all thirty home at the end");
        // The install brings the last ten home with its progress.
        a.screen = Screen::Installing;
        a.outcome = None;
        a.done_steps = 0;
        let start = view::gathered(&a).0;
        a.done_steps = steps::STEPS.len() - 1;
        assert!(view::gathered(&a).0 > start);
        // More gold on Summary than on Keyboard, at the same size.
        a.screen = Screen::Keyboard;
        let early = gold(&cells(&a, 160, 50));
        a.screen = Screen::Summary;
        let late = gold(&cells(&a, 120, 60));
        let _ = late;
        a.screen = Screen::Region;
        let later = gold(&cells(&a, 160, 50));
        assert!(later > early, "{early} {later}");
    }

    #[test]
    fn a_screens_heading_is_typed_in_as_it_comes() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::You;
        a.since = 0;
        let text = render_text(&a, 160, 50);
        assert!(!text.contains("Who will use this computer?"), "{text}");
        assert!(text.contains("Wh"), "{text}");
        a.since = 20;
        assert!(render_text(&a, 160, 50).contains("Who will use this computer?"));
    }

    /// Audit RX-IN-1, as the ISO test found it: the guided installer kept
    /// its lock on *Done*, so the repair started on another console while
    /// it waited there for the USB stick was refused. The lock goes once
    /// the install finished and let go of its disk, and only then.
    #[test]
    fn done_lets_go_of_the_installer_lock_only_after_the_disk_was_let_go() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Installing;
        assert!(!a.lets_go_of_the_lock(), "still installing");
        a.screen = Screen::Done;
        a.outcome = Some(Err("stopped".into()));
        assert!(
            !a.lets_go_of_the_lock(),
            "a stopped install runs again with R"
        );
        a.outcome = Some(Ok(()));
        a.closed = None;
        assert!(!a.lets_go_of_the_lock(), "the disk is not let go of yet");
        a.closed = Some(Err("busy".into()));
        assert!(!a.lets_go_of_the_lock(), "the new system is still in use");
        a.closed = Some(Ok(()));
        assert!(a.lets_go_of_the_lock());
    }

    #[test]
    fn a_finished_install_beats_its_wings_where_it_is_and_comes_to_rest() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.closed = Some(Ok(()));
        a.finished_in = Some(127);
        a.ran = confirmed_plan();
        a.done_steps = steps::STEPS.len();
        // The first frame: the whole bird where it was, no words yet.
        a.anim = 0;
        a.tick = 0;
        let first = cells(&a, 160, 50);
        assert!(bird_cells(&first) > 100);
        assert!(!render_text(&a, 160, 50).contains("Simurvan installed"));
        // Mid-beat its wings have moved, the bird whole where it is, the
        // words not yet in.
        a.anim = ANIM_FRAMES / 4;
        let mid = cells(&a, 160, 50);
        assert_ne!(mid, first);
        assert!(bird_cells(&mid) > 100, "the whole bird, where it is");
        assert!(!render_text(&a, 160, 50).contains("Simurvan installed"));
        // At rest again at the end of the flap, the same to the cell.
        a.anim = ANIM_FRAMES;
        assert_eq!(cells(&a, 160, 50), first);
        // The light runs through it, then the words come in, typed.
        a.anim = ANIM_FRAMES + 2;
        assert!(!render_text(&a, 160, 50).contains("Simurvan installed"));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        let text = render_text(&a, 160, 50);
        assert!(text.contains("Simurvan installed in 2:07"), "{text}");
        assert!(
            text.contains("encrypted") || text.contains("\u{00B7}"),
            "what was made: {text}"
        );
        let settled = cells(&a, 160, 50);
        assert_eq!(
            bird_cells(&settled),
            bird_cells(&first),
            "the same bird, home"
        );
        // A key skips straight to the settled screen, and nothing else.
        a.anim = 5;
        let _ = a.key(key(KeyCode::Char('x')));
        assert!(a.settled() && !a.quit);
        assert!(render_text(&a, 160, 50).contains("Simurvan installed in 2:07"));
    }

    #[test]
    fn a_small_screen_shows_done_at_once() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.closed = Some(Ok(()));
        a.finished_in = Some(45);
        a.anim = 0;
        assert!(render_text(&a, 60, 20).contains("Simurvan installed in 0:45"));
    }

    #[test]
    fn the_install_time_reads_as_a_clock() {
        assert_eq!(view::fmt_clock(0), "0:00");
        assert_eq!(view::fmt_clock(45), "0:45");
        assert_eq!(view::fmt_clock(127), "2:07");
        assert_eq!(view::fmt_clock(723), "12:03");
        assert_eq!(view::fmt_clock(3599), "59:59");
        assert_eq!(view::fmt_clock(3600), "1:00:00");
        assert_eq!(view::fmt_clock(3729), "1:02:09");
        assert_eq!(view::fmt_clock(36_000), "10:00:00");
    }

    #[test]
    fn the_whole_install_is_timed_from_its_first_step_to_its_end() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.event(&Event::Start(0, steps::STEPS[0]));
        a.began = Instant::now().checked_sub(Duration::from_secs(127));
        let mut log = InstallLog::new(&t.path().join("log"));
        install_finished(&mut a, &mut log, (Ok(()), Some(Ok(()))));
        assert_eq!(a.finished_in, Some(127));
        assert_eq!(a.screen, Screen::Done);
        // R after a stopped install times the new run from its own start.
        a.ran = confirmed_plan();
        let _ = a.again();
        assert_eq!(a.finished_in, None);
    }

    #[test]
    fn the_thread_shines_end_to_end_as_the_install_is_done() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        let lit = |a: &App| {
            view::thread(a, 80)[0]
                .spans
                .iter()
                .filter(|s| s.style.fg == Some(view_theme::LINEN))
                .count()
        };
        a.anim = view::SHINE / 2;
        assert!(lit(&a) > 0, "a light on the thread");
        a.anim = view::SHINE;
        assert_eq!(lit(&a), 0, "once, then the thread is gold");
    }

    #[test]
    fn a_stopped_install_lands_and_says_what_happened() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.step = Some(6);
        a.done_steps = 6;
        a.event(&Event::Detail("error: failed to commit transaction".into()));
        a.outcome = Some(Err("Install the base system: no space".into()));
        a.ran = confirmed_plan();
        assert_eq!(a.anim_len(), LAND_FRAMES);
        // From its first frame it says what stopped, what changed, the log.
        a.anim = 0;
        let text = render_text(&a, 160, 50);
        for said in [
            "The install stopped.",
            "Install the base system: no space",
            INSTALL_LOG,
            "R  try again",
            "D  hide the details",
            "Enter  leave",
        ] {
            assert!(text.contains(said), "{said}\n{text}");
        }
        assert!(
            text.contains("The disk was erased but Simurvan is not complete"),
            "{text}"
        );
        // Its gold cools to a dim amber: saffron at first, none at the end,
        // and never red.
        let tone = |b: &ratatui::buffer::Buffer, c| {
            b.content()
                .iter()
                .filter(|x| {
                    x.fg == c
                        && x.bg == view_theme::NIGHT
                        && ('\u{2580}'..='\u{259F}')
                            .contains(&x.symbol().chars().next().unwrap_or(' '))
                })
                .count()
        };
        let first = cells(&a, 160, 50);
        assert!(tone(&first, view_theme::SAFFRON) > 40);
        a.anim = LAND_FRAMES;
        let end = cells(&a, 160, 50);
        assert!(bird_cells(&end) > 40, "it lies there");
        assert_eq!(tone(&end, view_theme::SAFFRON), 0);
        assert!(tone(&end, view_theme::EMBER) > 40);
        assert_eq!(
            tone(&first, view_theme::CLAY) + tone(&end, view_theme::CLAY),
            0
        );
        a.anim = 0;
        let _ = a.key(key(KeyCode::Char('x')));
        assert!(a.anim_over() && !a.quit, "a key ends the landing only");
        // D puts the details away and back.
        let _ = a.key(key(KeyCode::Char('d')));
        assert!(!render_text(&a, 160, 50).contains("failed to commit"));
        let _ = a.key(key(KeyCode::Char('d')));
        assert!(render_text(&a, 160, 50).contains("failed to commit"));
        // R runs it again.
        let c = a.key(key(KeyCode::Char('r')));
        assert!(c.is_some());
        assert_eq!(
            (a.screen, a.anim, a.hide_log),
            (Screen::Installing, 0, false)
        );
    }

    #[test]
    fn a_true_colour_terminal_draws_the_palettes_own_values() {
        assert!(true_colour(Some("xterm-256color"), Some("truecolor")));
        assert!(!true_colour(Some("linux"), Some("truecolor")));
        assert!(!true_colour(Some("xterm"), None));
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.rgb = true;
        for s in [Screen::Welcome, Screen::You, Screen::Installing] {
            a.screen = s;
            let buf = cells(&a, 160, 50);
            assert!(
                buf.content()
                    .iter()
                    .all(|c| !matches!(c.fg, ratatui::style::Color::Indexed(_))
                        && !matches!(c.bg, ratatui::style::Color::Indexed(_))),
                "{s:?}"
            );
        }
    }

    #[test]
    fn every_screen_draws_at_console_sizes() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        a.set_regions(zones(), vec!["us".into()]);
        a.ways = vec![Install::Disk];
        a.hardware = Report::parse(
            "ok\tfirmware\tUEFI\nnote\twifi\tsomething\tuse a cable\nstop\tdisk /dev/sdb\tfailing\tanother disk\n",
        );
        for s in [
            Screen::Welcome,
            Screen::Keyboard,
            Screen::Disk,
            Screen::How,
            Screen::You,
            Screen::Region,
            Screen::Summary,
            Screen::Installing,
            Screen::Done,
        ] {
            a.screen = s;
            for (w, h) in [(80, 25), (100, 37), (160, 50)] {
                let text = render_text(&a, w, h);
                // The stepper names where the install is; the small name in
                // the corner is gone (the large one is the only one).
                // Welcome has no thread at all (ADR 0177).
                if s == Screen::Welcome {
                    assert!(
                        !text.contains(STEPPER[1]) && !text.contains(['\u{2500}', '\u{2501}']),
                        "{s:?} {w}x{h}\n{text}"
                    );
                } else {
                    assert!(
                        text.contains(STEPPER[stepper_at(s)]),
                        "{s:?} {w}x{h}\n{text}"
                    );
                }
                assert!(!text.contains("S I M U R V A N"), "{s:?} {w}x{h}");
            }
        }
        a.step = Some(6);
        a.done_steps = 6;
        a.outcome = Some(Err("Install the base system: no space".into()));
        a.screen = Screen::Done;
        assert!(render_text(&a, 100, 37).contains("The install stopped."));
    }

    /// Welcome as it stays, its text by row, and the rows the bird is on
    /// (ADR 0177).
    fn welcome_rows(a: &App, w: u16, h: u16) -> Vec<String> {
        render_text(a, w, h).lines().map(str::to_owned).collect()
    }

    /// The words on Welcome: every row with a letter in it, trimmed.
    fn welcome_words(a: &App, w: u16, h: u16) -> Vec<String> {
        welcome_rows(a, w, h)
            .into_iter()
            .filter(|r| r.chars().any(char::is_alphabetic))
            .map(|r| r.trim().to_owned())
            .collect()
    }

    #[test]
    fn welcome_says_only_its_name_and_how_to_go_on_when_every_check_passes() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        let _ = a.set_medium(Verdict::Good {
            key: medium::RELEASE_PRIMARY_FPR.into(),
            signer: Signer::Release,
            files: 9,
        });
        for (w, h) in [(80, 25), (100, 37), (120, 33), (160, 50)] {
            assert_eq!(
                welcome_words(&a, w, h),
                [view::WELCOME, view::CONTINUE],
                "{w}x{h}"
            );
        }
        // A check still running says nothing either.
        let _ = a.set_medium(Verdict::Checking { done: 1, total: 4 });
        assert_eq!(welcome_words(&a, 100, 37), [view::WELCOME, view::CONTINUE]);
    }

    #[test]
    fn welcome_has_no_card_thread_key_caps_or_ticks() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        let _ = a.set_medium(Verdict::Good {
            key: medium::RELEASE_PRIMARY_FPR.into(),
            signer: Signer::Release,
            files: 9,
        });
        for (w, h) in [(80, 25), (120, 33), (160, 50)] {
            let text = render_text(&a, w, h);
            for c in [
                '\u{256D}', '\u{256E}', '\u{2570}', '\u{256F}', '\u{2502}', // card
                '\u{2500}', '\u{2501}', '\u{25CF}', '\u{25CB}', // thread
                '\u{2713}', '\u{2715}', // ticks and crosses
            ] {
                assert!(!text.contains(c), "U+{:04X} at {w}x{h}\n{text}", c as u32);
            }
            for word in ["Keyboard", "Esc", "begin", "Wi-Fi", "repair", "leave"] {
                assert!(!text.contains(word), "{word} at {w}x{h}\n{text}");
            }
            assert_eq!(view::keys(&a), []);
        }
    }

    #[test]
    fn each_failing_check_is_one_line_on_welcome_with_d_for_details() {
        let t = tempfile::tempdir().expect("temp dir");
        let cases: Vec<(Verdict, &str)> = vec![
            (
                Verdict::Bad {
                    file: "arch/x86_64/airootfs.sfs".into(),
                    detail: "does not match the signed manifest".into(),
                },
                "The USB stick could not be verified",
            ),
            (
                Verdict::Unavailable {
                    detail: "the stick is gone".into(),
                },
                "The USB stick could not be verified",
            ),
            (
                Verdict::Good {
                    key: "AB".repeat(20),
                    signer: Signer::Other,
                    files: 9,
                },
                "The USB stick is not signed by Simurvan's release key",
            ),
            (Verdict::Off, "The USB stick was not checked"),
        ];
        for (v, line) in cases {
            let mut a = app(t.path());
            let _ = a.set_medium(v);
            for (w, h) in [(80, 25), (120, 33)] {
                let words = welcome_words(&a, w, h);
                assert_eq!(words.len(), 3, "{w}x{h} {words:?}");
                assert_eq!(words[..2], [view::WELCOME, view::CONTINUE]);
                assert_eq!(words[2], format!("{line} \u{2014} press  D  for details"));
            }
            // D opens the details and closes them again.
            let _ = a.key(key(KeyCode::Char('d')));
            assert!(a.why && welcome_words(&a, 120, 33).len() > 3);
            let _ = a.key(key(KeyCode::Char('D')));
            assert!(!a.why && welcome_words(&a, 120, 33).len() == 3);
        }
        // A computer that is not ready, in clay, Enter held back.
        let mut a = app(t.path());
        a.hardware =
            Report::parse("stop\tfirmware\tlegacy BIOS\tstart the computer in UEFI mode\n");
        assert_eq!(
            view::concerns(&a),
            [("This computer is not ready for Simurvan", view_theme::CLAY)]
        );
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Welcome);
        assert!(render_text(&a, 80, 25).contains("start the computer in UEFI mode"));
    }

    #[test]
    fn welcome_fits_80x25_with_everything_it_can_say() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        a.hardware =
            Report::parse("stop\tsecure boot\ton\tturn Secure Boot off in the firmware settings\n");
        let _ = a.set_medium(Verdict::Bad {
            file: "arch/x86_64/airootfs.sfs".into(),
            detail: "does not match the signed manifest".into(),
        });
        a.speech = true;
        a.why = true;
        let text = render_text(&a, 80, 25);
        for want in [
            view::WELCOME,
            view::CONTINUE,
            "Esc  leave",
            "This computer is not ready for Simurvan",
            "The USB stick could not be verified",
            "turn Secure Boot off",
            "the install medium is damaged",
        ] {
            assert!(text.contains(want), "{want}\n{text}");
        }
        // Nothing is cut off at the foot: the last line written has a blank
        // row under it.
        let rows = welcome_rows(&a, 80, 25);
        assert!(rows.last().is_some_and(|r| r.trim().is_empty()), "{text}");
        // With less to say, the bird is there above the words.
        a.why = false;
        a.speech = false;
        let rows = welcome_rows(&a, 80, 25);
        let title = rows
            .iter()
            .position(|r| r.contains(view::WELCOME))
            .expect("title");
        assert!(
            rows[..title].iter().any(|r| r.contains('\u{2588}')),
            "{}",
            rows.join("\n")
        );
    }

    #[test]
    fn welcomes_bird_is_whole_without_an_outline() {
        let t = tempfile::tempdir().expect("temp dir");
        let a = app(t.path());
        for (w, h) in [(80, 25), (120, 33), (160, 50)] {
            let mut term =
                Terminal::new(ratatui::backend::TestBackend::new(w, h)).expect("terminal");
            term.draw(|f| view::draw(f, &a)).expect("draw");
            let buf = term.backend().buffer().clone();
            let mut gold = 0;
            for c in buf.content() {
                if c.symbol().trim().is_empty() {
                    continue;
                }
                // The thirty birds' rim is hairline: none here, every cell
                // of the bird in its gold.
                assert_ne!(c.fg, view_theme::HAIRLINE, "an outline cell at {w}x{h}");
                if c.symbol()
                    .chars()
                    .all(|ch| ('\u{2580}'..='\u{259F}').contains(&ch))
                {
                    gold += 1;
                }
            }
            assert!(gold > 100, "{gold} cells of bird at {w}x{h}");
        }
    }

    #[test]
    fn welcomes_arrival_is_the_same_every_time_and_any_key_ends_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = app(t.path());
        a.since = 0;
        let frames: Vec<String> = (0..=view::WELCOME_FRAMES)
            .map(|n| {
                a.since = n;
                render_text(&a, 120, 33)
            })
            .collect();
        for (n, f) in frames.iter().enumerate() {
            a.since = n;
            assert_eq!(&render_text(&a, 120, 33), f, "frame {n} differs");
        }
        // It moves, then stays: the first frame has no words yet, the last
        // is Welcome as it stays.
        assert!(!frames[0].contains(view::WELCOME));
        a.since = SINCE_MAX;
        let settled = render_text(&a, 120, 33);
        assert_eq!(frames[view::WELCOME_FRAMES], settled);
        assert_ne!(frames[view::WELCOME_FRAMES / 2], settled);
        // Any key ends it, and does what it does (D opens nothing to show).
        for k in [KeyCode::Char('x'), KeyCode::Char('d'), KeyCode::Left] {
            a.since = 3;
            a.why = false;
            let _ = a.key(key(k));
            assert_eq!(a.screen, Screen::Welcome);
            assert_eq!(a.since, SINCE_MAX, "{k:?}");
        }
        a.since = 3;
        let _ = a.key(key(KeyCode::Enter));
        assert_eq!(a.screen, Screen::Keyboard);
    }

    #[test]
    fn a_screen_reader_is_asked_for_on_the_kernel_command_line() {
        assert!(speaks(Some(
            "archisobasedir=arch archisosearchuuid=2026 fbcon=nodefer accessibility=on quiet\n"
        )));
        assert!(speaks(Some("accessibility=1")));
        assert!(speaks(Some("accessibility=")));
        for no in [
            None,
            Some(""),
            Some("archisobasedir=arch quiet splash"),
            Some("accessibility=off"),
            Some("accessibility=0"),
            Some("accessibility=no"),
            Some("noaccessibility=on"),
        ] {
            assert!(!speaks(no), "{no:?}");
        }
    }

    #[test]
    fn a_tools_tab_or_escape_never_reaches_the_console() {
        // efibootmgr: "Boot0001* Simurvan\tHD(1,GPT,...,0x800,0x100000)".
        let shown = fit("Boot0001* Simurvan\tHD(1,GPT,0x800)\u{1b}[0m\r", 80);
        assert_eq!(shown, "Boot0001* Simurvan HD(1,GPT,0x800)[0m");
        assert!(!shown.chars().any(char::is_control));
        let cut = fit("a\tb\tc\td", 4);
        assert_eq!(cut, "a b\u{2026}");
    }

    #[test]
    fn the_bar_weighs_each_step_by_its_time_and_the_time_left_follows_the_pace() {
        // Nothing done: no bar, no time left.
        let e = estimate(&PACE_IMAGE, 0, Some(0), 0, None, 0);
        assert_eq!(
            e,
            Estimate {
                permille: 0,
                left: None
            }
        );
        // Nine of twelve steps done is not 75%: the base system is most of it.
        let e = estimate(&PACE_IMAGE, 6, Some(6), 0, None, 6);
        assert!(e.permille < 120, "{e:?}");
        assert_eq!(e.left, None, "too early to say: {e:?}");
        // Halfway through the copy the step reports, twice the reference pace.
        let e = estimate(&PACE_IMAGE, 6, Some(6), 44, Some((50, 100)), 50);
        assert!((400..500).contains(&e.permille), "{e:?}");
        assert!(matches!(e.left, Some(l) if (50..80).contains(&l)), "{e:?}");
        // A step that says nothing never shows as finished before it is.
        let e = estimate(&PACE_IMAGE, 6, Some(6), 10_000, None, 10_000);
        assert!(e.permille < 1000 && e.left.is_some(), "{e:?}");
        // A step past the end, or nothing running: no panic, nothing made up.
        let e = estimate(&PACE_IMAGE, 99, Some(99), 1, None, 100);
        assert_eq!(
            e,
            Estimate {
                permille: 1000,
                left: None
            }
        );
        // Online, the download is the long part.
        let on = estimate(&PACE_ONLINE, 6, Some(6), 0, None, 300);
        let off = estimate(&PACE_IMAGE, 6, Some(6), 0, None, 300);
        assert!(on.permille > off.permille, "{on:?} {off:?}");
    }

    #[test]
    fn the_time_left_reads_in_whole_minutes() {
        assert_eq!(fmt_left(5), "under a minute left");
        assert_eq!(fmt_left(60), "about 1 minute left");
        assert_eq!(fmt_left(119), "about 1 minute left");
        assert_eq!(fmt_left(120), "about 2 minutes left");
        assert_eq!(fmt_left(150), "about 3 minutes left");
        assert_eq!(fmt_left(600), "about 10 minutes left");
    }

    #[test]
    fn a_step_reporting_how_far_it_is_moves_the_bar_and_shows_the_time_left() {
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Installing;
        for i in 0..6 {
            a.event(&Event::Start(i, steps::STEPS[i]));
            a.event(&Event::Done(i));
        }
        a.event(&Event::Start(6, steps::STEPS[6]));
        a.event(&Event::Progress(3, 4));
        assert_eq!(a.part, Some((3, 4)));
        // A new step forgets the last one's part.
        a.event(&Event::Done(6));
        a.event(&Event::Start(7, steps::STEPS[7]));
        assert_eq!(a.part, None);
        a.outcome = Some(Ok(()));
        assert_eq!(
            a.estimate(),
            Estimate {
                permille: 1000,
                left: None
            }
        );
    }

    /// A console that failed during the install (a hung-up console, `EIO`
    /// from a read) ended the event loop, and the process's exit took the
    /// install thread with it in the middle of a step (audit CR-22). The
    /// install must run to its end first, its outcome in the log and in
    /// the error.
    #[test]
    fn a_console_error_during_the_install_lets_it_run_to_its_end() {
        use std::sync::Arc;
        use std::sync::atomic::{AtomicBool, Ordering};
        let t = tempfile::tempdir().expect("temp dir");
        let path = t.path().join("install.log");
        let mut log = InstallLog::new(&path);
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Installing;
        let (tx, rx) = mpsc::channel::<Result<Event, Finished>>();
        let ended = Arc::new(AtomicBool::new(false));
        let job_ended = Arc::clone(&ended);
        let mut worker = spawn_install(&tx, move |progress| {
            progress(Event::Start(0, steps::STEPS[0]));
            std::thread::sleep(Duration::from_millis(300));
            progress(Event::Done(0));
            job_ended.store(true, Ordering::SeqCst);
            (Ok(()), Some(Ok(())))
        });
        assert!(worker.is_some(), "the install thread did not start");
        let r = leave(
            Err("Input/output error (os error 5)".into()),
            &mut a,
            &rx,
            &mut log,
            &mut worker,
        );
        assert!(
            ended.load(Ordering::SeqCst),
            "left before the install ended"
        );
        assert!(worker.is_none(), "the ended thread is let go of");
        assert_eq!(a.outcome, Some(Ok(())));
        let why = r.err().unwrap_or_default();
        assert!(why.contains("os error 5"), "{why}");
        assert!(why.contains("it finished"), "{why}");
        assert!(why.contains(INSTALL_LOG), "{why}");
        let written = std::fs::read_to_string(&path).expect("install log");
        assert!(written.contains(" ok [1]"), "{written}");
        assert!(written.contains("=== installed"), "{written}");
    }

    /// The outcome read while its thread was still exiting used to be
    /// taken, one frame later, for a thread that ended without one: a
    /// finished install was turned into "stopped unexpectedly" (CI job
    /// 148762701314). The outcome stands, and the thread is let go of.
    #[test]
    fn an_outcome_read_before_its_thread_exits_stands() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut log = InstallLog::new(&t.path().join("install.log"));
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Installing;
        let (tx, rx) = mpsc::channel::<Result<Event, Finished>>();
        let (exit_tx, exit_rx) = mpsc::channel::<()>();
        let (sent_tx, sent_rx) = mpsc::channel::<()>();
        let sender = tx.clone();
        let mut worker = Some(std::thread::spawn(move || {
            let _ = sender.send(Err((Ok(()), Some(Ok(())))));
            let _ = sent_tx.send(());
            // Still exiting when the outcome is read.
            let _ = exit_rx.recv_timeout(Duration::from_millis(200));
        }));
        sent_rx
            .recv_timeout(Duration::from_secs(10))
            .expect("the outcome was sent");
        receive(&mut a, &rx, &mut log, &mut worker);
        assert_eq!(a.outcome, Some(Ok(())));
        let _ = exit_tx.send(());
        let until = Instant::now() + Duration::from_secs(10);
        while worker.as_ref().is_some_and(|w| !w.is_finished()) && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(10));
        }
        receive(&mut a, &rx, &mut log, &mut worker);
        assert_eq!(a.outcome, Some(Ok(())), "a finished install stays finished");
        assert_eq!(a.screen, Screen::Done);
        assert!(worker.is_none(), "the ended thread is let go of");
    }

    /// The install thread sends its outcome last and ends a moment later.
    /// When one poll of the event loop takes the outcome while the thread
    /// is still ending, and the next poll finds the thread over with
    /// nothing new, the install it already heard finish is still the one
    /// shown: it is not said to have stopped unexpectedly (seen as a red
    /// `a_console_error_during_the_install_lets_it_run_to_its_end` on CI,
    /// job 148677177696; on a real install *Done* would call a good
    /// install a bug).
    #[test]
    fn an_outcome_taken_before_the_thread_ended_is_kept_when_it_ends() {
        let t = tempfile::tempdir().expect("temp dir");
        let path = t.path().join("install.log");
        let mut log = InstallLog::new(&path);
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Installing;
        let (tx, rx) = mpsc::channel::<Result<Event, Finished>>();
        let (release, held) = mpsc::channel::<()>();
        // The thread's outcome is in the channel; the thread itself has not
        // ended yet (it waits here, as the real one does in its last
        // microseconds after the send).
        tx.send(Err((Ok(()), Some(Ok(())))))
            .expect("send the outcome");
        let handle = std::thread::spawn(move || {
            let _ = held.recv();
        });
        let mut worker = Some(handle);
        receive(&mut a, &rx, &mut log, &mut worker);
        assert_eq!(a.outcome, Some(Ok(())), "the outcome is taken");
        assert!(worker.is_some(), "the thread has not ended yet");
        release.send(()).expect("release the thread");
        let until = Instant::now() + Duration::from_secs(10);
        while worker.as_ref().is_some_and(|w| !w.is_finished()) && Instant::now() < until {
            std::thread::sleep(Duration::from_millis(5));
        }
        receive(&mut a, &rx, &mut log, &mut worker);
        assert!(worker.is_none(), "the ended thread is let go of");
        assert_eq!(a.outcome, Some(Ok(())), "a good install stays good");
        assert_eq!(a.closed, Some(Ok(())));
        let written = std::fs::read_to_string(&path).expect("install log");
        assert!(!written.contains("stopped unexpectedly"), "{written}");
    }

    /// Without an install running, leaving is what the loop returned.
    #[test]
    fn leaving_without_an_install_returns_at_once() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut log = InstallLog::new(&t.path().join("install.log"));
        let mut a = App::new(Vec::new(), Vec::new());
        let (_tx, rx) = mpsc::channel::<Result<Event, Finished>>();
        let mut worker = None;
        assert_eq!(leave(Ok(()), &mut a, &rx, &mut log, &mut worker), Ok(()));
        assert_eq!(
            leave(Err("gone".into()), &mut a, &rx, &mut log, &mut worker),
            Err("gone".into())
        );
        assert_eq!(a.outcome, None);
    }

    /// A panic in the install thread used to end it without an outcome:
    /// the screen stayed on *Installing* (where Ctrl+C is refused) with
    /// nothing running. It must end on *Done* as a failed install that
    /// says it stopped unexpectedly, with the panic's message.
    #[test]
    #[allow(clippy::panic, reason = "the install job panics on purpose")]
    fn a_panic_in_the_install_thread_ends_on_done_as_a_failed_install() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut log = InstallLog::new(&t.path().join("install.log"));
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Installing;
        let (tx, rx) = mpsc::channel::<Result<Event, Finished>>();
        let mut worker = spawn_install(&tx, |progress| {
            progress(Event::Start(0, steps::STEPS[0]));
            panic!("index out of bounds: the len is 0 but the index is 0");
        });
        assert!(worker.is_some(), "the install thread did not start");
        let until = Instant::now() + Duration::from_secs(10);
        while a.screen == Screen::Installing && Instant::now() < until {
            receive(&mut a, &rx, &mut log, &mut worker);
            std::thread::sleep(Duration::from_millis(10));
        }
        assert_eq!(a.screen, Screen::Done, "still on Installing");
        assert!(matches!(a.outcome, Some(Err(_))), "{:?}", a.outcome);
        let why = a.outcome.clone().and_then(Result::err).unwrap_or_default();
        assert!(why.contains("stopped unexpectedly"), "{why}");
        assert!(why.contains("the len is 0 but the index is 0"), "{why}");
        assert!(why.contains(INSTALL_LOG), "{why}");
        assert_eq!(a.closed, None);
        assert_eq!(a.step, Some(0), "the step it got to is kept");
        assert!(worker.is_none(), "the ended thread is let go of");
        let logged = std::fs::read_to_string(t.path().join("install.log")).expect("log");
        assert!(
            logged.contains("=== stopped: the installer stopped unexpectedly"),
            "{logged}"
        );
    }

    #[test]
    fn a_stopped_install_runs_the_same_plan_again_on_r() {
        let mut a = App::new(Vec::new(), Vec::new());
        a.screen = Screen::Done;
        a.outcome = Some(Err("Install the base system: no space".into()));
        // No plan kept (never started here): R does nothing, Enter leaves.
        assert!(a.key(key(KeyCode::Char('r'))).is_none());
        assert_eq!(a.screen, Screen::Done);
        assert!(!a.quit);
        // With the plan it ran: R starts it again from a clean screen.
        let c = confirmed_plan();
        assert!(c.is_some(), "no plan for the test disk");
        let Some(c) = c else { return };
        a.ran = Some(c.clone());
        a.done_steps = 6;
        a.step = Some(6);
        a.notes.push("x".into());
        a.log.push_back("y".into());
        assert_eq!(a.key(key(KeyCode::Char('r'))), Some(c));
        assert_eq!(a.screen, Screen::Installing);
        assert_eq!((a.step, a.done_steps, a.outcome.clone()), (None, 0, None));
        assert!(a.notes.is_empty() && a.log.is_empty());
        // A finished install never runs again.
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        assert!(a.key(key(KeyCode::Char('r'))).is_none());
    }

    #[test]
    fn the_install_log_keeps_every_line_without_control_characters() {
        let d = tempfile::tempdir();
        assert!(d.is_ok());
        let Ok(d) = d else { return };
        let p = d.path().join("run/simurvan/install.log");
        let mut l = InstallLog::new(&p);
        l.begin();
        l.event(&Event::Start(0, steps::STEPS[0]));
        for i in 0..(LOG_KEEP + 10) {
            l.event(&Event::Detail(format!("./f{i}\tx\u{1b}[0m")));
        }
        l.event(&Event::Progress(1, 2));
        l.end(&Err("Partition: sfdisk failed".into()));
        let t = std::fs::read_to_string(&p).unwrap_or_default();
        assert!(t.contains("=== install begins"));
        assert!(t.contains(&format!("./f{} x[0m", LOG_KEEP + 9)), "{t}");
        assert!(!t.contains('\u{1b}') && !t.contains('\t'));
        assert!(
            t.trim_end()
                .ends_with("=== stopped: Partition: sfdisk failed")
        );
        // A log that cannot be written is left out, nothing more.
        let mut none = InstallLog::new(Path::new("/proc/no/such/install.log"));
        none.begin();
    }

    #[test]
    fn the_log_says_once_per_run_on_which_terminal_the_interface_reads_keys() {
        // ADR 0153: the ISO E2E sends a console nothing before this line
        // names it; tests/e2e/live-lib.sh's e2e_tui_count reads it in
        // exactly this shape.
        let t = tempfile::tempdir().expect("temp dir");
        let p = t.path().join("install.log");
        let mut log = InstallLog::new(&p);
        log.reads_keys("/dev/tty2", Duration::from_millis(9_340));
        log.begin();
        let mut again = InstallLog::new(&p);
        again.reads_keys("/dev/tty3", Duration::from_millis(1_060));
        let t = std::fs::read_to_string(&p).expect("log");
        let lines: Vec<&str> = t.lines().collect();
        assert_eq!(
            lines,
            [
                "[   0s] the interface reads keys on /dev/tty2 (9.3 s after the installer started)",
                "[   0s] === install begins",
                "[   0s] the interface reads keys on /dev/tty3 (1.1 s after the installer started)",
            ],
            "{t}"
        );
        let lib = std::fs::read_to_string(
            Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/e2e/live-lib.sh"),
        )
        .expect("tests/e2e/live-lib.sh");
        assert!(
            lib.contains(&format!("\\] {READS_KEYS} ")),
            "live-lib.sh does not look for \"{READS_KEYS}\""
        );
    }

    #[test]
    fn the_interface_says_it_reads_keys_once_its_first_frame_is_drawn() {
        let t = tempfile::tempdir().expect("temp dir");
        let a = ready(t.path());
        let p = t.path().join("run/simurvan/install.log");
        let mut log = InstallLog::new(&p);
        let up = Up {
            terminal: "/dev/tty2".into(),
            started: Instant::now(),
        };
        let mut term =
            Terminal::new(ratatui::backend::TestBackend::new(100, 30)).expect("terminal");
        assert_eq!(first_frame(&mut term, &a, &mut log, &up), Ok(()));
        let drawn: String = term
            .backend()
            .buffer()
            .content()
            .iter()
            .map(ratatui::buffer::Cell::symbol)
            .collect();
        assert!(drawn.trim() != "", "nothing drawn");
        let logged = std::fs::read_to_string(&p).expect("log");
        let lines: Vec<&str> = logged.lines().collect();
        assert_eq!(lines.len(), 1, "{logged}");
        assert!(
            lines[0].starts_with("[   0s] the interface reads keys on /dev/tty2 ("),
            "{logged}"
        );
    }

    #[test]
    fn the_host_name_follows_the_user_name_until_it_is_typed() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.model = "XPS 13 9310".into();
        a.screen = Screen::You;
        typ(&mut a, "Saman Shirdel");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you[4], "saman-xps-13-9310");
        // A typed user name moves it too.
        typ(&mut a, "x");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you[4], "samanx-xps-13-9310");
        // Typed by hand: it stays.
        a.you_field = 4;
        typ(&mut a, "1");
        a.you_field = 1;
        assert!(a.key(key(KeyCode::Backspace)).is_none());
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you[4], "samanx-xps-13-93101");
    }

    #[test]
    fn a_short_password_is_warned_about_once_and_kept_on_a_second_enter() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::You;
        a.you_field = 2;
        typ(&mut a, "pw");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you_field, 2);
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("easy to guess"))
        );
        let text = render_text(&a, 100, 40);
        assert!(!text.contains("pw "), "the password is not shown");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you_field, 3);
        // A long one goes on at once.
        a.you_field = 2;
        typ(&mut a, "-longer-now");
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!(a.you_field, 3);
    }

    #[test]
    fn a_low_battery_waits_for_the_charger_at_the_confirmation() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.power = || {
            Some(hardware::Power {
                on_ac: false,
                percent: Some(12),
            })
        };
        // Answers that pass (audit IC-5), so the charger is what is tested.
        a.you = [
            "Saman".into(),
            "saman".into(),
            "pw".into(),
            "pw".into(),
            "simurvan".into(),
        ];
        a.pass = [
            "correct horse battery".into(),
            "correct horse battery".into(),
        ];
        a.plan = Plan::new(&a.disks, a.answers()).ok();
        a.screen = Screen::Summary;
        // Install Simurvan, then Erase and install.
        for k in [KeyCode::Right, KeyCode::Enter, KeyCode::Right] {
            let _ = a.key(key(k));
        }
        assert!(a.key(key(KeyCode::Enter)).is_none());
        assert_eq!((a.screen, a.sure), (Screen::Summary, Some(1)));
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("battery is at 12%"))
        );
        assert!(
            render_text(&a, 120, 40).contains("battery is at 12%"),
            "said on the question"
        );
        a.power = || {
            Some(hardware::Power {
                on_ac: true,
                percent: Some(12),
            })
        };
        let _ = a.key(key(KeyCode::Enter));
        assert!(!a.error.as_deref().is_some_and(|e| e.contains("battery")));
        // On the charger the install is confirmed; it waits for the stick.
        assert!(a.pending.is_some(), "{:?}", a.error);
    }

    #[test]
    fn done_shows_the_recovery_key_only_after_a_good_install() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        a.closed = Some(Ok(()));
        a.recovery = Some("111111-222222-333333-444444-555555-666666-777777-888888".into());
        // The installer's 1280x800 console is 160 columns; 100 still fits.
        let text = render_text(&a, 100, 40);
        assert!(text.contains("recovery key: write it down now"), "{text}");
        assert!(text.contains("Forgot the passphrase? Type this at its prompt, dashes included."));
        assert!(text.contains("111111-222222-333333-444444-555555-666666-777777-888888"));
        a.recovery = None;
        assert!(!render_text(&a, 120, 40).contains("recovery key"));
    }

    #[test]
    fn the_recovery_key_qr_code_is_half_blocks_with_a_quiet_zone() {
        let k = "111111-222222-333333-444444-555555-666666-777777-888888";
        let rows = qr_rows(k);
        // Version 3 (29 modules) + 2 x 4 quiet: 37 wide, 19 rows.
        assert_eq!(rows.len(), 19);
        assert!(rows.iter().all(|r| r.chars().count() == 37));
        // The quiet zone is light all round: full blocks on top.
        assert!(rows[0].chars().all(|c| c == '\u{2588}'));
        assert!(
            rows[..16]
                .iter()
                .all(|r| r.starts_with("\u{2588}") && r.ends_with('\u{2588}'))
        );
        assert!(rows[18].chars().all(|c| c == '\u{2580}'));
        // What a phone sees: each cell back to two modules, light drawn,
        // 4 pixels a module; it decodes to the key.
        let n = 37;
        let px = 4;
        let mut light = vec![vec![false; n]; n];
        for (i, r) in rows.iter().enumerate() {
            for (x, c) in r.chars().enumerate() {
                let (top, bottom) = match c {
                    '\u{2588}' => (true, true),
                    '\u{2580}' => (true, false),
                    '\u{2584}' => (false, true),
                    _ => (false, false),
                };
                light[2 * i][x] = top;
                if 2 * i + 1 < n {
                    light[2 * i + 1][x] = bottom;
                }
            }
        }
        let mut img = rqrr::PreparedImage::prepare_from_greyscale(n * px, n * px, |x, y| {
            if light[y / px][x / px] { 255 } else { 0 }
        });
        let grids = img.detect_grids();
        assert_eq!(grids.len(), 1);
        assert_eq!(grids[0].decode().map(|(_, s)| s).ok().as_deref(), Some(k));
        // On a tall screen it is shown; on a short one only the text.
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        a.closed = Some(Ok(()));
        a.recovery = Some(k.into());
        // The installer's console: 1280x800 in the 16 px font.
        assert!(render_text(&a, 160, 50).contains(&rows[5]));
        let short = render_text(&a, 160, 30);
        assert!(short.contains(k) && !short.contains(&rows[5]), "{short}");
    }

    /// Answers the repair's commands: one unencrypted Simurvan on /dev/vda.
    struct Rx(std::cell::RefCell<Vec<String>>);
    impl simurvan_system::Exec for Rx {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let cmd = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            self.0.borrow_mut().push(cmd.clone());
            Ok(match cmd.as_str() {
                c if c.starts_with("lsblk -J") => r#"{"blockdevices":[
                  {"path":"/dev/vda","pkname":null,"partlabel":null,"fstype":null,"model":"QEMU","size":42949672960},
                  {"path":"/dev/vda1","pkname":"/dev/vda","partlabel":"Simurvan EFI","fstype":"vfat","model":null,"size":1073741824},
                  {"path":"/dev/vda2","pkname":"/dev/vda","partlabel":"Simurvan","fstype":"btrfs","model":null,"size":41000000000}
                ]}"#
                .into(),
                "arch-chroot /mnt simurvan doctor" => "[ ok ] boot  Limine\n[ ok ] rollback\n".into(),
                "arch-chroot /mnt simurvan rollback --list" => {
                    "    #  date  type  description\n    1  2026-12-02 03:00:00  single  Simurvan as installed\n    4  2026-12-03 10:00:00  before  simurvan update\n".into()
                }
                _ => String::new(),
            })
        }
        fn live(&self, _: &str, _: &[&str]) -> Result<i32, simurvan_system::Error> {
            Ok(0)
        }
    }

    /// ADR 0070: the installer hands the live ISO's Simurgh over to its
    /// first frame through the boot screen's script, and only where that
    /// script is (an installed system or a plain Arch has none).
    #[test]
    fn the_boot_screen_is_handed_over_only_where_the_live_iso_has_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Rx(std::cell::RefCell::new(Vec::new())),
            arch: simurvan_system::Arch::X86_64,
        };
        hand_over_boot_screen(&m);
        assert!(m.exec.0.borrow().is_empty(), "{:?}", m.exec.0.borrow());
        let script = t.path().join(BOOT_SCREEN.trim_start_matches('/'));
        std::fs::create_dir_all(script.parent().expect("a parent")).expect("dirs");
        std::fs::write(&script, "#!/bin/sh\n").expect("script");
        hand_over_boot_screen(&m);
        assert_eq!(
            *m.exec.0.borrow(),
            ["/usr/local/lib/simurvan/boot-screen handover"]
        );
    }

    #[test]
    fn r_on_welcome_repairs_an_installed_system_and_asks_before_going_back() {
        let t = tempfile::tempdir().expect("temp dir");
        std::fs::create_dir_all(t.path().join("mnt/boot")).expect("mounted system fixture");
        let mut a = ready(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: Rx(std::cell::RefCell::new(Vec::new())),
            arch: simurvan_system::Arch::X86_64,
        };
        // R is not shown on Welcome (ADR 0177), but said to a screen
        // reader, and works either way.
        assert!(!render_text(&a, 120, 40).contains("repair"));
        a.speech = true;
        assert!(render_text(&a, 120, 40).contains("R  repair an installed Simurvan"));
        a.speech = false;
        let _ = a.key(key(KeyCode::Char('r')));
        assert_eq!(a.screen, Screen::Rescue);
        assert!(render_text(&a, 120, 40).contains("Looking for an installed Simurvan"));
        a.rescue_step(&m);
        assert!(render_text(&a, 120, 40).contains("/dev/vda2  on /dev/vda"));
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        assert!(a.error.is_none(), "{:?}", a.error);
        let text = render_text(&a, 120, 40);
        assert!(text.contains("It is open at /mnt"), "{text}");
        assert!(
            !text.contains("Look again"),
            "no install steps beside Repair"
        );
        // The doctor: its output on screen.
        for _ in 0..3 {
            let _ = a.key(key(KeyCode::Down));
        }
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        let text = render_text(&a, 120, 40);
        assert!(
            text.contains("Check the system (simurvan doctor): done")
                && text.contains("[ ok ] rollback"),
            "{text}"
        );
        let _ = a.key(key(KeyCode::Enter));
        // Back to as installed: asked once, done on the second Enter.
        for _ in 0..5 {
            let _ = a.key(key(KeyCode::Up));
        }
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        assert!(render_text(&a, 120, 40).contains("Enter again"));
        assert!(!m.exec.0.borrow().iter().any(|c| c.contains("--factory")));
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        assert!(
            m.exec
                .0
                .borrow()
                .iter()
                .any(|c| c == "arch-chroot /mnt simurvan rollback --factory")
        );
        let log =
            std::fs::read_to_string(t.path().join("run/simurvan/repair.log")).unwrap_or_default();
        assert!(
            log.contains("[ ok ] rollback") && log.contains("Back to the system as installed"),
            "{log}"
        );
        let _ = a.key(key(KeyCode::Enter));
        // An earlier snapshot, newest first, asked once.
        let _ = a.key(key(KeyCode::Down));
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        let text = render_text(&a, 120, 40);
        assert!(
            text.find("simurvan update") < text.find("Simurvan as installed"),
            "{text}"
        );
        let _ = a.key(key(KeyCode::Enter));
        assert!(render_text(&a, 120, 40).contains("Enter again: snapshot 4"));
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        assert!(
            m.exec
                .0
                .borrow()
                .iter()
                .any(|c| c == "arch-chroot /mnt simurvan rollback 4")
        );
        let _ = a.key(key(KeyCode::Enter));
        // Esc closes it: unmounted, back on Welcome.
        let _ = a.key(key(KeyCode::Esc));
        a.rescue_step(&m);
        assert_eq!(a.screen, Screen::Welcome);
        assert!(m.exec.0.borrow().iter().any(|c| c == "umount -R /mnt"));
    }

    /// [`Rx`], but the commands starting with `fails` fail with `stderr`.
    struct RxFailing {
        rx: Rx,
        fails: &'static str,
        stderr: &'static str,
    }
    impl simurvan_system::Exec for RxFailing {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let out = self.rx.output(program, args)?;
            let cmd = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            if cmd.starts_with(self.fails) {
                return Err(simurvan_system::Error::Failed {
                    program: program.to_owned(),
                    code: Some(1),
                    stderr: self.stderr.to_owned(),
                });
            }
            Ok(out)
        }
        fn live(&self, _: &str, _: &[&str]) -> Result<i32, simurvan_system::Error> {
            Ok(0)
        }
    }

    /// The repair opened on /dev/vda2 with `m`, on its menu.
    fn rescue_opened<E: simurvan_system::Exec>(t: &Path, m: &Machine<E>) -> App {
        std::fs::create_dir_all(t.join("mnt/boot")).expect("mounted system fixture");
        let mut a = ready(t);
        let _ = a.key(key(KeyCode::Char('r')));
        a.rescue_step(m);
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(m);
        assert!(a.error.is_none(), "{:?}", a.error);
        a
    }

    /// Audit RX-IN-9: disks that cannot be read are said as such, never
    /// as a computer with no Simurvan on it.
    #[test]
    fn a_disk_list_that_fails_says_why_not_that_there_is_no_simurvan() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: RxFailing {
                rx: Rx(std::cell::RefCell::new(Vec::new())),
                fails: "lsblk -J",
                stderr: "lsblk: failed to access sysfs directory: /sys/dev/block",
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let mut a = ready(t.path());
        let _ = a.key(key(KeyCode::Char('r')));
        a.rescue_step(&m);
        let text = render_text(&a, 120, 40);
        assert!(
            text.contains("this computer's disks could not be read")
                && text.contains("lsblk: failed to access")
                && !text.contains("No installed Simurvan was found"),
            "{text}"
        );
    }

    #[test]
    fn a_snapshot_list_that_fails_says_why_not_that_there_are_none() {
        // Audit IL-11: a broken chroot is when the repair is needed.
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: RxFailing {
                rx: Rx(std::cell::RefCell::new(Vec::new())),
                fails: "arch-chroot /mnt simurvan rollback --list",
                stderr: "chroot: failed to run command 'simurvan': No such file or directory",
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let mut a = rescue_opened(t.path(), &m);
        let _ = a.key(key(KeyCode::Down));
        let _ = a.key(key(KeyCode::Enter));
        a.rescue_step(&m);
        let e = a.error.clone().unwrap_or_default();
        assert!(
            e.contains("No such file or directory") && !e.contains("no snapshots"),
            "{e}"
        );
    }

    #[test]
    fn a_repair_that_cannot_let_go_of_the_system_says_so() {
        // Audit IM-05: something still holds /mnt, so the LUKS mapping
        // stays; the person is told, not left to a wrong-passphrase error.
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: RxFailing {
                rx: Rx(std::cell::RefCell::new(Vec::new())),
                fails: "cryptsetup close simurvan-rescue",
                stderr: "Device simurvan-rescue is still in use.",
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let mut a = rescue_opened(t.path(), &m);
        let mapper = t.path().join("dev/mapper/simurvan-rescue");
        std::fs::create_dir_all(mapper.parent().expect("parent")).expect("dev/mapper");
        std::fs::write(&mapper, "").expect("mapper");
        let _ = a.key(key(KeyCode::Esc));
        a.rescue_step(&m);
        assert_eq!(a.screen, Screen::Welcome);
        let e = a.error.clone().unwrap_or_default();
        assert!(e.contains("still in use"), "{e:?}");
    }

    #[test]
    fn done_waits_for_the_recovery_keys_last_group_typed_back() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.anim = ANIM_FRAMES + SETTLE_FRAMES;
        a.closed = Some(Ok(()));
        a.recovery = Some("111111-222222-333333-444444-555555-666666-777777-888888".into());
        let _ = a.key(key(KeyCode::Enter));
        assert!(!a.quit);
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("last 6 digits"))
        );
        typ(&mut a, "888887");
        let _ = a.key(key(KeyCode::Enter));
        assert!(!a.quit);
        let _ = a.key(key(KeyCode::Backspace));
        typ(&mut a, "8");
        assert!(render_text(&a, 120, 40).contains("typed back: 888888"));
        let _ = a.key(key(KeyCode::Enter));
        assert!(a.quit);
        // Without a recovery key, Enter goes on at once.
        let mut b = ready(t.path());
        b.screen = Screen::Done;
        b.outcome = Some(Ok(()));
        b.anim = ANIM_FRAMES + SETTLE_FRAMES;
        let _ = b.key(key(KeyCode::Enter));
        assert!(b.quit);
    }

    /// ADR 0027 decision 4: nobody leaves *Done* without having typed the
    /// recovery key's last group back. Ctrl+C was checked before that, so
    /// it left (and restarted the machine) with the key, which existed only
    /// on that screen, never written down.
    #[test]
    fn ctrl_c_on_done_waits_for_the_recovery_key_too() {
        let t = tempfile::tempdir().expect("temp dir");
        let ctrl_c = KeyEvent {
            code: KeyCode::Char('c'),
            modifiers: KeyModifiers::CONTROL,
            kind: KeyEventKind::Press,
            state: KeyEventState::NONE,
        };
        let mut a = ready(t.path());
        a.screen = Screen::Done;
        a.outcome = Some(Ok(()));
        a.closed = Some(Ok(()));
        a.recovery = Some("111111-222222-333333-444444-555555-666666-777777-123456".into());
        // During the animation too: it is skipped, and nobody leaves.
        let _ = a.key(ctrl_c);
        assert!(!a.quit);
        assert!(a.anim_over());
        let _ = a.key(ctrl_c);
        assert!(!a.quit);
        assert!(
            a.error
                .as_deref()
                .is_some_and(|e| e.contains("recovery key")),
            "{:?}",
            a.error
        );
        typ(&mut a, "123456");
        let _ = a.key(ctrl_c);
        assert!(a.quit, "typed back: Ctrl+C leaves");
        // A failed install has no key to keep: Ctrl+C leaves at once.
        let mut b = ready(t.path());
        b.screen = Screen::Done;
        b.outcome = Some(Err("Install the base system: no space".into()));
        b.anim = ANIM_FRAMES + SETTLE_FRAMES;
        b.recovery = None;
        let _ = b.key(ctrl_c);
        assert!(b.quit);
    }

    #[test]
    fn a_us_keyboard_on_a_local_time_clock_in_iran_selects_tehran() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.rtc_offset = || Some(210);
        a.map.sel = 0; // us
        a.guess_zone();
        assert_eq!(a.timezone(), "Asia/Tehran");
        a.rtc_offset = || Some(60);
        a.zone.sel = 0;
        a.guess_zone();
        assert_eq!(a.timezone(), "UTC");
    }

    #[test]
    fn a_zone_chosen_by_hand_is_not_guessed_over() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        a.rtc_offset = || Some(210);
        a.screen = Screen::Region;
        a.zone.sel = 3; // Iraq, by hand
        a.guess_zone();
        assert_eq!(a.timezone(), "Asia/Baghdad");
    }

    /// iwd over busctl: one station and one passphrase network, connected
    /// once joined.
    struct Iwd(std::cell::RefCell<Vec<String>>);
    impl simurvan_system::Exec for Iwd {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let cmd = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            self.0.borrow_mut().push(cmd.clone());
            let joined = self
                .0
                .borrow()
                .iter()
                .any(|c| c.ends_with("Network Connect"));
            if cmd.ends_with("GetManagedObjects") {
                return Ok(format!(
                    r#"{{"data":[{{
                  "/i/0/4":{{"net.connman.iwd.Station":{{}}}},
                  "/i/0/4/home":{{"net.connman.iwd.Network":{{"Name":{{"data":"Home"}},"Type":{{"data":"psk"}},"Connected":{{"data":{joined}}}}}}}
                }}]}}"#
                ));
            }
            if cmd.ends_with("GetOrderedNetworks") {
                return Ok(r#"{"data":[[["/i/0/4/home",-6000]]]}"#.into());
            }
            Ok(String::new())
        }
        fn live(&self, _: &str, _: &[&str]) -> Result<i32, simurvan_system::Error> {
            Ok(0)
        }
    }

    #[test]
    fn w_on_welcome_joins_wifi_with_a_passphrase_kept_for_the_new_system() {
        let t = tempfile::tempdir().expect("temp dir");
        let mut a = ready(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: Iwd(std::cell::RefCell::new(Vec::new())),
            arch: simurvan_system::Arch::X86_64,
        };
        // W is not shown on Welcome (ADR 0177), but said to a screen
        // reader, and works either way.
        assert!(!render_text(&a, 120, 40).contains("Wi-Fi"));
        a.speech = true;
        assert!(render_text(&a, 120, 40).contains("W  Wi-Fi"));
        a.speech = false;
        let _ = a.key(key(KeyCode::Char('w')));
        assert_eq!(a.screen, Screen::Wifi);
        assert!(render_text(&a, 120, 40).contains("Looking for Wi-Fi networks"));
        a.wifi_step(&m, std::time::Duration::ZERO);
        let text = render_text(&a, 120, 40);
        assert!(
            text.contains("Home") && text.contains("passphrase"),
            "{text}"
        );
        let narrow = render_text(&a, 100, 40);
        assert!(
            !narrow.contains("Welcome"),
            "no install steps beside Wi-Fi: {narrow}"
        );
        let _ = a.key(key(KeyCode::Enter));
        typ(&mut a, "correct horse");
        assert!(!render_text(&a, 120, 40).contains("correct horse"));
        let _ = a.key(key(KeyCode::Enter));
        a.wifi_step(&m, std::time::Duration::ZERO);
        assert!(a.error.is_none(), "{:?}", a.error);
        let text = render_text(&a, 120, 40);
        assert!(
            text.contains("Joined Home.") && text.contains("connected"),
            "{text}"
        );
        assert_eq!(
            std::fs::read_to_string(t.path().join("var/lib/iwd/Home.psk")).unwrap_or_default(),
            "[Security]\nPassphrase=correct horse\n"
        );
        assert!(
            !m.exec
                .0
                .borrow()
                .iter()
                .any(|c| c.contains("correct horse"))
        );
        let _ = a.key(key(KeyCode::Esc));
        assert_eq!(a.screen, Screen::Welcome);
    }

    /// The console sizes the screens are checked at (ADR 0182): 1366x768,
    /// 1920x1080 and 3840x2160 in the font `console-font` picks for each,
    /// and 80x25.
    const CONSOLES: [(u16, u16); 4] = [(170, 48), (160, 45), (240, 67), (80, 25)];

    /// The VM's disk at *Summary*: erased, encrypted or not.
    fn summary_of(encrypt: bool) -> App {
        let mut a = sample_vm().expect("sample");
        a.enter_how();
        a.encrypt = usize::from(encrypt);
        if encrypt {
            a.pass = ["simurgh-of-qaf".into(), "simurgh-of-qaf".into()];
        }
        a.plan = Plan::new(&a.disks, a.answers()).ok();
        assert!(a.plan.is_some());
        a.screen = Screen::Summary;
        a
    }

    /// ADR 0182: a disk without a model is named by how it is attached,
    /// its kernel name dim right beside it, and its map's legend names
    /// every stretch with a swatch in the stretch's colour.
    #[test]
    fn a_disk_without_a_model_is_named_by_how_it_is_attached() {
        let a = sample_vm().expect("sample");
        assert_eq!(disk_map::name(&a.disks[0]), "Virtio disk");
        for (w, h) in CONSOLES {
            let text = render_text(&a, w, h);
            assert!(
                text.contains("\u{203a} Virtio disk \u{00B7} 30 GB  vda "),
                "{w}x{h}:\n{text}"
            );
            assert!(
                text.contains("\u{2584}\u{2584} start-up 1 GB    \u{2584}\u{2584} Linux \u{201c}simurvan\u{201d} 29 GB"),
                "{w}x{h}:\n{text}"
            );
        }
    }

    /// ADR 0182: a way the disk does not offer is a row that cannot be
    /// chosen, its reason on the same line, in the disk screen's units.
    #[test]
    fn how_says_why_a_way_is_not_offered_on_one_line() {
        let mut a = sample_vm().expect("sample");
        a.enter_how();
        assert_eq!(a.ways, [Install::Disk]);
        for (w, h) in CONSOLES {
            let text = render_text(&a, w, h);
            assert!(
                text.contains("How should Simurvan use this disk?"),
                "{w}x{h}:\n{text}"
            );
            assert!(
                text.contains("Install next to what is there  \u{2014}  needs 20 GB of free space"),
                "{w}x{h}:\n{text}"
            );
            assert!(
                !text.contains("GiB") && !text.contains("onto Disk"),
                "{w}x{h}:\n{text}"
            );
        }
    }

    /// ADR 0182: the summary in three groups, the user once and as the
    /// administrator, the keyboard by its name, the erase in one line
    /// naming the disk, and the buttons on every console size.
    #[test]
    fn the_summary_is_grouped_and_whole_on_every_console() {
        for encrypt in [false, true] {
            let a = summary_of(encrypt);
            for (w, h) in CONSOLES {
                let text = render_text(&a, w, h);
                for said in [
                    "Storage \u{2500}",
                    "You \u{2500}",
                    "This computer \u{2500}",
                    "Disk           Virtio disk \u{00B7} 30 GB  vda",
                    "Username       saman (administrator)",
                    "Computer name  saman-simurvan",
                    "Keyboard       English (US)",
                    if encrypt {
                        "Encryption     On"
                    } else {
                        "Encryption     Off"
                    },
                    "Everything on Virtio disk \u{00B7} 30 GB (vda) will be erased.",
                    "\u{2039} Change something        Install Simurvan",
                ] {
                    assert!(text.contains(said), "{w}x{h}: {said} missing:\n{text}");
                }
                for gone in ["looks after", "Your name", "User  ", "Keyboard       us"] {
                    assert!(!text.contains(gone), "{w}x{h}: {gone} still there:\n{text}");
                }
            }
        }
    }

    /// ADR 0182: the key captions are parchment on every screen, as
    /// legible on *Summary* as anywhere.
    #[test]
    fn the_key_captions_are_legible() {
        let a = summary_of(false);
        let mut t = Terminal::new(ratatui::backend::TestBackend::new(160, 45)).expect("terminal");
        t.draw(|f| draw(f, &a)).expect("draw");
        let buf = t.backend().buffer().clone();
        let y = (0..45)
            .rev()
            .find(|&y| {
                (0..160)
                    .map(|x| buf[(x, y)].symbol())
                    .collect::<String>()
                    .contains("choose")
            })
            .expect("the footer");
        let x = (0..155)
            .find(|&x| (x..x + 6).map(|x| buf[(x, y)].symbol()).collect::<String>() == "choose")
            .expect("choose");
        assert_eq!(buf[(x, y)].fg, view_theme::PARCHMENT);
    }
}
