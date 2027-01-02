//! `simurvan`: the command-line entry point of Simurvan.
//!
//! Exit codes are part of the public interface (see docs/CLI.md):
//! 0 success, 1 a check or validation failed or the machine's state
//! refused (busy, layout, no space), 2 usage error, 3 I/O error, 4 done
//! with a part skipped and tried again later.
//!
//! Nothing here writes to stdout with `print!` or `println!`: they panic
//! (exit 101) on a reader that went away, and stop the command half way
//! (audit CR-18). Output goes through [`emit`] or [`say!`].
#![deny(clippy::print_stdout)]

use clap::{Parser, Subcommand};
use simurvan_config::{ConfigError, Severity};
use simurvan_doctor::{Host, Status};
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// A line of a command's report on stdout, as `println!` takes it, through
/// [`say`]: never a panic, never a stop.
macro_rules! say {
    ($($arg:tt)*) => {
        $crate::say(&format!("{}\n", format_args!($($arg)*)))
    };
}

/// A line on stderr, as `eprintln!` takes it, through [`tell`]: never a
/// panic, so a terminal that hung up does not turn an update's verdict
/// into exit 101 (audit RX-SY-13, ADR 0154).
macro_rules! tell {
    ($($arg:tt)*) => {
        $crate::tell(&format!("{}\n", format_args!($($arg)*)))
    };
}

mod about_panel;
mod appearance_panel;
mod apps;
mod apps_live;
mod bt_agent;
mod channel;
mod clip;
mod defaults;
mod drives;
mod emoji;
mod firmware_panel;
mod font_panel;
mod here;
mod keyboard_panel;
mod layouts;
mod machine;
mod menu_keys;
mod monitor_panel;
mod nvim_live;
mod pointer_panel;
mod project_panel;
mod repo;
mod shell_cmds;
mod status_wake;
mod syncdb;
mod sys_cmds;
mod system_panel;
mod theme_apply;
mod theme_films;
mod theme_import;
mod theme_list;
mod theme_manifest;
mod theme_spec;
mod theme_still;
mod vendor;
use shell_cmds::{NetCmd, OnOff, PowerAuto, WifiCmd};

const EXIT_FAILED: u8 = 1;
const EXIT_USAGE: u8 = 2;
const EXIT_IO: u8 = 3;
/// The work is done and kept, but part of it was skipped and is tried
/// again later (ADR 0131): an update whose state fact could not be made
/// true. Never 0, so a script, the E2E and the update notification tell
/// it from a clean success.
const EXIT_SKIPPED: u8 = 4;

#[derive(Debug, Parser)]
#[command(
    name = "simurvan",
    version,
    about = "Simurvan — the system that remembers your work"
)]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Debug, Subcommand)]
enum Command {
    /// Read-only health checks for this machine. Safe to run anytime.
    Doctor,
    /// Work with system.toml.
    #[command(subcommand)]
    Config(ConfigCmd),
    /// Built-in themes: list, check, and render app configs.
    #[command(subcommand)]
    Theme(ThemeCmd),
    /// Machine status as JSON (Wi-Fi, battery, brightness, …).
    Status {
        /// Keep running and print a new line whenever something changes.
        #[arg(long)]
        watch: bool,
        /// Seconds between reads of battery and brightness with --watch
        /// (1..=60). These are file reads only.
        #[arg(long, default_value_t = 2)]
        interval: u64,
        /// Seconds between reads of Wi-Fi and the power profile with
        /// --watch (5..=3600), only where there is no system bus; with one
        /// they are read when the bus says they changed (ADR 0332).
        #[arg(long, default_value_t = 30)]
        helper_interval: u64,
    },
    /// Wi-Fi networks and the radio.
    #[command(subcommand)]
    Wifi(WifiCmd),
    /// The network in use: address, DNS, ping, speed test, QR code.
    #[command(subcommand)]
    Net(NetCmd),
    /// Screen brightness in percent (never below 5): `40` sets it, `+5` and
    /// `-5` step it, `--dim 30` saves the level and dims (idle), `--restore`
    /// brings the saved level back.
    Brightness {
        #[arg(allow_hyphen_values = true, required_unless_present_any = ["dim", "restore"])]
        value: Option<String>,
        #[arg(long, value_name = "PERCENT", conflicts_with_all = ["value", "restore"])]
        dim: Option<u8>,
        #[arg(long, conflicts_with = "value")]
        restore: bool,
    },
    /// Set the power profile: power-saver, balanced or performance.
    PowerProfile { profile: String },
    /// Automatic power profiles on a laptop: performance on the charger,
    /// balanced on battery, power saver at 20 percent or less (ADR 0261).
    /// `on` and `off` need root; `watch` is the service.
    PowerAuto {
        #[arg(value_enum)]
        action: PowerAuto,
    },
    /// Do not disturb.
    Dnd {
        #[arg(value_enum)]
        state: OnOff,
    },
    /// Night light (warm screen).
    NightLight {
        #[arg(value_enum)]
        state: OnOff,
    },
    /// Projects from system.toml.
    #[command(subcommand)]
    Project(ProjectCmd),
    /// The Simurvan menu's Install section: languages, browsers and apps
    /// to add or remove with one tap (ADR 0234).
    #[command(subcommand)]
    Apps(AppsCmd),
    /// Upgrade the system between two snapshots; a failed or broken upgrade
    /// is undone automatically. Needs root.
    Update {
        /// Show what would be upgraded; change nothing (no root needed).
        #[arg(long)]
        dry_run: bool,
        /// Do not ask pacman's questions; take the defaults.
        #[arg(long, short = 'y')]
        yes: bool,
        /// Read update settings from this system.toml.
        #[arg(long)]
        file: Option<PathBuf>,
        /// Install these packages, with the update's snapshots, health
        /// check and trial boot. Nothing else is upgraded; refused while an
        /// installed package has an upgrade (run `simurvan update` first).
        #[arg(long, num_args = 1.., value_name = "PACKAGE", conflicts_with = "dry_run")]
        add: Vec<String>,
        /// Only bring the machine's state facts up to date (see `simurvan
        /// state`), with the update's snapshots, health check and undo; no
        /// pacman, so no network. Used for a hardware row with nothing to
        /// install (simurvan-hardware-later).
        #[arg(long, conflicts_with_all = ["dry_run", "add"])]
        state_only: bool,
        /// Try again the state facts an earlier update skipped (see
        /// `simurvan state`), as --state-only does, once each one's wait
        /// since its last failure is over; nothing when none is due. Run
        /// at boot by simurvan-state-retry.service (ADR 0131).
        #[arg(long, conflicts_with_all = ["dry_run", "add", "state_only", "recover"])]
        retry_pending: bool,
        /// Finish an update that was cut off (power loss, crash): undo it
        /// back to its pre snapshot. Run at boot by
        /// simurvan-update-recover.service; harmless when there is none.
        #[arg(long, conflicts_with_all = ["dry_run", "yes", "file", "add", "state_only"])]
        recover: bool,
        /// With --recover: reboot when the undo left the running kernel
        /// without its modules (used by the boot service).
        #[arg(long, requires = "recover")]
        reboot_if_needed: bool,
        /// With --dry-run: the upgrades as JSON, for the Updates panel
        /// (ADR 0210), each with its download size (ADR 0338).
        #[arg(long, requires = "dry_run")]
        json: bool,
        /// Follow this channel first (stable, rc or edge; ADR 0374), then
        /// update: one password for the menu's Switch and update. Never
        /// installs an older version than the one here.
        #[arg(long, value_name = "CHANNEL", conflicts_with_all = ["dry_run", "add", "state_only", "retry_pending", "recover", "status"])]
        channel: Option<String>,
        /// Say each step as a line the Updates panel reads (`simurvan-progress
        /// {json}`): the download in bytes, each package installed, and at
        /// the end whether a restart is needed (ADR 0338).
        #[arg(long, conflicts_with = "dry_run")]
        progress: bool,
        /// Whether an update, recovery, rollback or boot change runs now,
        /// as one JSON line (`{"running","pid"}`), read without root from
        /// its live lock owner: one that was killed is not running (ADR
        /// 0368).
        #[arg(long, conflicts_with_all = ["dry_run", "yes", "file", "add", "state_only", "retry_pending", "recover", "progress"])]
        status: bool,
    },
    /// Make an earlier snapshot the whole system again, from the next boot.
    /// The current system is kept and can be restored. Needs root.
    Rollback {
        /// Snapshot number (see --list).
        #[arg(required_unless_present_any = ["list", "factory", "bring_back", "data_at"])]
        number: Option<u32>,
        /// List the snapshots you can roll back to.
        #[arg(long, conflicts_with_all = ["number", "factory"])]
        list: bool,
        /// Back to the system as it was installed (its snapshot "Simurvan
        /// as installed"); /home and the current system are kept.
        #[arg(long, conflicts_with = "number")]
        factory: bool,
        /// With --list: the snapshots as JSON, for the Updates panel
        /// (ADR 0210).
        #[arg(long, requires = "list")]
        json: bool,
        /// Move the app and service data a rollback left in its kept root
        /// (the newest one whose data waits, or KEPT, an @.broken-<id>) into
        /// the system at the next boot; what the system wrote there since is
        /// kept beside it. Refused while a rollback waits for its restart
        /// (ADR 0260).
        #[arg(long, value_name = "KEPT", num_args = 0..=1, default_missing_value = "", conflicts_with_all = ["number", "list", "factory"])]
        bring_back: Option<String>,
        /// Run by simurvan-appdata.service: `boot` (before any service)
        /// or `shutdown` (after every service).
        #[arg(long, hide = true, value_parser = ["boot", "shutdown"], conflicts_with_all = ["number", "list", "factory", "bring_back"])]
        data_at: Option<String>,
    },
    /// Kernel files in /boot (run by a pacman hook; rarely by hand).
    #[command(subcommand, hide = true)]
    Boot(BootCmd),
    /// This machine's layer, /etc/simurvan (ADR 0028).
    #[command(subcommand)]
    Machine(MachineCmd),
    /// The machine's system state facts (ADR 0029) and where each stands.
    /// Only `simurvan update` changes them.
    State {
        /// Exit 1 when a fact is not true yet (needs an update or a reboot).
        #[arg(long)]
        check: bool,
    },
    /// The running desktop's screens.
    #[command(subcommand)]
    Monitors(MonitorsCmd),
    /// Keyboard layouts and repeat, for the Keyboard panel (ADR 0190).
    #[command(subcommand)]
    Keyboard(KeyboardCmd),
    /// The Simurvan menu's data (ADR 0303).
    #[command(subcommand)]
    Menu(MenuCmd),
    /// Drives plugged in: mounted when they may be, encrypted ones asked
    /// about (ADR 0316).
    #[command(subcommand)]
    Drives(DrivesCmd),
    /// Bluetooth pairing, for the shell (ADR 0264).
    #[command(subcommand)]
    Bluetooth(BluetoothCmd),
    /// Touchpad and mouse, for the Keyboard panel (ADR 0205).
    #[command(subcommand)]
    Pointer(PointerCmd),
    /// The update channel (ADR 0374): Stable, Release candidate or Edge.
    /// With no command, the channel followed and the version here.
    Channel {
        #[command(subcommand)]
        cmd: Option<ChannelCmd>,
        /// As JSON, for the shell.
        #[arg(long)]
        json: bool,
    },
    /// Window layouts, each workspace its own (ADR 0370): Tile, Main,
    /// Scroll, Stack or Float.
    #[command(subcommand)]
    Layouts(LayoutsCmd),
    /// The Fonts room in the Simurvan menu (ADR 0339).
    #[command(subcommand)]
    Font(FontCmd),
    /// The Appearance page in the Simurvan menu (ADR 0195).
    #[command(subcommand)]
    Appearance(AppearanceCmd),
    /// What this machine's hardware needs (ADR 0042).
    #[command(subcommand)]
    Hardware(HardwareCmd),
    /// The Update and System groups of the Simurvan menu, About, and Date
    /// and time (ADR 0218).
    #[command(subcommand)]
    System(SystemCmd),
    /// Start a part of the desktop again (ADR 0338): `simurvan restart
    /// shell` after an update, or when the shell misbehaves.
    #[command(subcommand)]
    Restart(RestartCmd),
    /// Firmware versions and updates from the device makers, through
    /// fwupd: nothing is asked of the LVFS until you say yes (ADR 0221).
    #[command(subcommand)]
    Firmware(FirmwareCmd),
    /// The app that opens each kind of thing: web browser, terminal, text
    /// editor, files, mail, documents, images, video, music, archives
    /// (ADR 0259). The keys and "open in terminal" follow it.
    #[command(subcommand)]
    Defaults(DefaultsCmd),
    /// The clipboard's history (ADR 0329): what `wl-paste --watch` runs
    /// on every copy, and the pictures it no longer names taken away.
    #[command(subcommand)]
    Clip(ClipCmd),
    /// Every emoji the system's font draws, with its English name, its
    /// skin tones and its words in your languages, as JSON for the menu's
    /// Emoji tab (ADR 0330).
    #[command(subcommand)]
    Emoji(EmojiCmd),
    /// Start a program in the folder of the window in front: the folder
    /// Files shows, or the one the terminal's shell is in; else home
    /// (ADR 0219). `--show` also gives the folder as the last argument.
    Here {
        /// Also give the folder as the program's last argument (Files).
        #[arg(long)]
        show: bool,
        /// The program and its arguments, after `--`.
        #[arg(last = true, required = true)]
        program: Vec<String>,
    },
}

#[derive(Debug, Subcommand)]
enum ClipCmd {
    /// Read one copy from standard input (`text`, `image`, `files`) and print it
    /// as one line of JSON; a picture is kept under its own hash.
    Capture {
        /// `text`, `image`, or `files` (the text/uri-list watcher).
        #[arg(value_parser = ["text", "image", "files"])]
        what: String,
    },
    /// Take away the kept pictures the history file no longer names.
    Sweep {
        /// The shell's history file.
        history: PathBuf,
    },
}

#[derive(Debug, Subcommand)]
enum EmojiCmd {
    /// The emoji, their groups, tones and words, as one line of JSON; a
    /// missing unicode-emoji package is `{"missing":"unicode-emoji"}`.
    Index {
        /// A keyboard layout of yours (`ir`, `de`): its language's words
        /// are searched too. Repeat for each.
        #[arg(long = "layout")]
        layouts: Vec<String>,
    },
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum RestartCmd {
    /// The desktop shell (bar, panels, notifications, menu), with
    /// Hyprland's config read again first, so an error it kept goes too.
    Shell,
    /// Wi-Fi, off and on again.
    Wifi,
    /// Bluetooth, off and on again.
    Bluetooth,
    /// Sound (`PipeWire` and `WirePlumber`).
    Sound,
}

#[derive(Debug, Subcommand)]
enum SystemCmd {
    /// This computer and system, as JSON (the About panel).
    About,
    /// The time zone, network time and the zones there are, as JSON.
    Time,
    /// Exit 0 when `NetworkManager` reaches the internet, 1 when not.
    Online,
    /// Set the clock from the network now.
    TimeSync,
    /// Change the time zone to one `timedatectl list-timezones` lists.
    Timezone { zone: String },
    /// Turn Wi-Fi off and on again.
    WifiRestart,
    /// Turn Bluetooth off and on again.
    BluetoothRestart,
    /// Start `PipeWire` and `WirePlumber` again.
    SoundRestart,
    /// Start the desktop shell again.
    ShellRestart,
    /// Change this account's password, in a terminal.
    Password,
    /// The health check (`simurvan doctor`), in a terminal.
    Doctor,
    /// Restart into the computer's firmware setup (UEFI only).
    FirmwareSetup,
}

#[derive(Debug, Subcommand)]
enum FirmwareCmd {
    /// Everything the Firmware panel shows, as JSON: devices, versions,
    /// updates, the answer kept, and why an update cannot be done.
    Status,
    /// Each device's firmware version and whether it can be updated.
    Devices,
    /// Say what turning updates on sends; `on` or `off` keeps the answer
    /// (needs root).
    Consent {
        #[arg(value_parser = ["on", "off"])]
        answer: Option<String>,
    },
    /// Ask the LVFS for its list of firmware now (only once turned on).
    Refresh,
    /// Apply a device's update: a snapshot first; without `--yes` it only
    /// says what it would do and what cannot be undone (needs root).
    Update {
        /// The device id `simurvan firmware devices` gives.
        device: String,
        #[arg(long)]
        yes: bool,
    },
}

#[derive(Debug, Subcommand)]
enum HardwareCmd {
    /// Print what this machine's hardware needs by Simurvan's hardware
    /// table: packages, kernel arguments, module options, services, the
    /// GPU the desktop runs on, and each table row that fired with what
    /// made it fire. Reads /sys and /proc only; installs nothing.
    Plan {
        /// Print the plan as JSON.
        #[arg(long)]
        json: bool,
        /// Read ROOT/sys and ROOT/proc (tests).
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
    /// Make the plan again and compare it with what the install recorded
    /// (/var/lib/simurvan/hardware-plan.json): hardware added since the
    /// install, and what it needs (ADR 0046). Installs nothing.
    Check {
        /// Add what is new to the record, so simurvan-hardware-later
        /// installs it at the first boot with a network, and start its
        /// timer when something waits. Run at every boot by
        /// simurvan-hardware-check.service; needs root.
        #[arg(long)]
        apply: bool,
        /// Read and write under ROOT (tests); never starts a timer.
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
    /// How the kernel modules the hardware plan builds on this machine
    /// with DKMS stand (ADR 0068: Broadcom's wl), for every installed
    /// kernel, read from the module trees. One line each, tab separated:
    /// `built ROW MODULE KERNEL RELEASE`; `missing ROW MODULE KERNEL
    /// RELEASE WHAT TODO`; `held ROW MODULE KERNEL RELEASE WHY TODO` (that
    /// kernel's update held back, ADR 0073); `waiting ROW MODULES
    /// later|pending` (its packages are not installed). Changes nothing.
    Modules {
        /// Read under ROOT (tests).
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
}

#[derive(Debug, Subcommand)]
enum MachineCmd {
    /// Find this machine's screens and GPU and write what they need into
    /// /etc/simurvan (monitors.lua, env.lua, client.env, machine.txt), and
    /// the bar's date from the time zone (bar.json, ADR 0138). A file there
    /// without Simurvan's first line is the admin's and is kept. Run at
    /// install and at every boot (simurvan-machine.service); needs root.
    Detect {
        /// Read ROOT/sys and write ROOT/etc/simurvan (tests).
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
    /// Print the kernel modules of the drivers this machine's GPUs use, one
    /// per line: the fallback initramfs carries these and no other GPU's
    /// driver or firmware (its simurvan-kms hook, ADR 0035).
    GpuModules {
        /// Read ROOT/sys (tests).
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
    /// Keep the GPU's driver off the display from the next boot (ADR 0052):
    /// the firmware's framebuffer shows the login, drawn by the CPU. Run by
    /// the login's safety net after the login screen failed for a display
    /// cause at this boot; applied with `simurvan update --state-only`.
    DisplayFallback {
        /// no-display (no DRM card, no framebuffer) or gles-below-3
        /// (Hyprland found no OpenGL ES 3.0).
        #[arg(long)]
        cause: String,
        /// Read ROOT/sys and ROOT/proc (tests).
        #[arg(long, hide = true, default_value = "/")]
        root: PathBuf,
    },
    /// Try the GPU's driver again from the next boot (undoes
    /// display-fallback); needs root.
    DisplayRetry,
}

#[derive(Debug, Subcommand)]
enum AppearanceCmd {
    /// The choice, the theme showing now and the pictures to offer, as JSON.
    Get,
    /// Change the appearance: kept in ~/.config/simurvan/appearance.json and
    /// applied at once. What is not given stays as it is.
    Set {
        /// A built-in theme, such as sunset (the default), soar or night
        /// (`simurvan theme list`); turns By hour off.
        #[arg(long)]
        theme: Option<String>,
        /// Porcelain by day, Night by night: on or off.
        #[arg(long, value_parser = ["on", "off"])]
        by_hour: Option<String>,
        /// By hour: day from HH:MM.
        #[arg(long)]
        day_from: Option<String>,
        /// By hour: night from HH:MM.
        #[arg(long)]
        night_from: Option<String>,
        /// theme, saffron, teal, pomegranate, pistachio, rose or lapis.
        #[arg(long)]
        accent: Option<String>,
        /// Application windows' border: 1 to 3 px.
        #[arg(long)]
        border: Option<u8>,
        /// Between windows: 0, 4, 6 or 12 px.
        #[arg(long)]
        gaps: Option<u8>,
        /// small, normal or large.
        #[arg(long)]
        text: Option<String>,
        /// The menu's and panels' edge: hairline (the theme's own) or
        /// window (like the windows' border).
        #[arg(long, value_parser = ["hairline", "window"])]
        edge: Option<String>,
        /// A picture's full path, or `colour` for the theme's colour.
        #[arg(long)]
        wallpaper: Option<String>,
        /// Glass: the desktop blurred behind the windows, the bar, the
        /// menu and the panels: on or off (ADR 0371).
        #[arg(long, value_parser = on_off)]
        glass: Option<bool>,
        /// Rounded corners on windows and the shell's surfaces: on or off
        /// (ADR 0371).
        #[arg(long, value_parser = on_off)]
        rounded: Option<bool>,
    },
    /// With By hour on, put on the theme for this minute.
    Tick,
}

#[derive(Debug, Clone, Subcommand)]
enum FontCmd {
    /// The fonts that can be the interface font, and the ones in use.
    List {
        /// As JSON, for the shell.
        #[arg(long)]
        json: bool,
    },
    /// The interface and code fonts in use, from the Fonts room's file
    /// alone: cheap, and nothing marked seen (for the shell's start).
    Current {
        /// As JSON, for the shell.
        #[arg(long)]
        json: bool,
    },
    /// Choose the interface or code font, kept in
    /// ~/.config/fontconfig/conf.d/60-simurvan-fonts.conf.
    Set {
        /// The interface (sans-serif) font.
        #[arg(long, value_name = "FAMILY")]
        interface: Option<String>,
        /// The code (monospace) font.
        #[arg(long, value_name = "FAMILY")]
        mono: Option<String>,
    },
}

#[derive(Debug, Clone, Subcommand)]
enum ChannelCmd {
    /// What choosing a channel would mean here: the version it serves,
    /// and whether that is newer than this machine (nothing is changed).
    Peek {
        /// stable, rc or edge.
        name: String,
        #[arg(long)]
        json: bool,
    },
    /// Follow a channel from now on (root): the next update moves to it,
    /// and never to an older version than the one installed.
    Set {
        /// stable, rc or edge.
        name: String,
    },
}

#[derive(Debug, Clone, Copy, Subcommand)]
enum PointerCmd {
    /// The touchpad and mouse now, and whether a touchpad is there, as JSON.
    Get,
    /// Change the touchpad and mouse: applied at once and kept in
    /// ~/.config/simurvan/input.lua. What is not given stays as it is.
    Set {
        /// Touchpad: content follows the fingers.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        natural_scroll: Option<bool>,
        /// Touchpad: a tap is a click.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        tap_to_click: Option<bool>,
        /// Touchpad: ignored while typing.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        disable_while_typing: Option<bool>,
        /// A mouse wheel scrolls like a touchpad.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        mouse_natural_scroll: Option<bool>,
        /// Pointer speed, -10 (slowest) to 10; 0 is the default.
        #[arg(long, allow_hyphen_values = true)]
        speed: Option<i32>,
        /// The touchpad itself: off stops it; the keyboard and a mouse
        /// still work.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        touchpad: Option<bool>,
    },
}

#[derive(Debug, Clone, Subcommand)]
enum LayoutsCmd {
    /// The settings and every workspace's layout, as JSON.
    Get,
    /// A workspace's layout: kept, applied and read back; undone whole,
    /// with one notice, when it did not hold.
    Set {
        /// The workspace by its number; the one in front when not given.
        #[arg(long, value_name = "N")]
        workspace: Option<String>,
        /// tile, main, scroll, stack or float.
        layout: String,
    },
    /// Keep a new workspace's screen layout, only where it has none
    /// (hypr/layouts.lua, when a workspace is made).
    Adopt { workspace: String, layout: String },
    /// Change the settings, kept in ~/.config/simurvan/layouts.json.
    Config {
        /// The layout a new workspace takes on a wide screen.
        #[arg(long, value_parser = layout_name)]
        wide: Option<String>,
        /// ... on a tall (portrait) screen.
        #[arg(long, value_parser = layout_name)]
        tall: Option<String>,
        /// ... on any other screen.
        #[arg(long, value_parser = layout_name)]
        other: Option<String>,
        /// One window on a wide screen: centred (16:9) or full.
        #[arg(long, value_parser = ["centred", "full"])]
        single: Option<String>,
        /// Dialogs and pickers float, centred.
        #[arg(long, value_name = "on|off", value_parser = on_off)]
        dialogs: Option<bool>,
        /// The layout's glyph on the bar: always, changed or never.
        #[arg(long, value_parser = ["always", "changed", "never"])]
        bar: Option<String>,
    },
}

fn layout_name(s: &str) -> Result<String, String> {
    layouts::Layout::parse(s)
        .map(|l| l.name().to_owned())
        .ok_or_else(|| "tile, main, scroll, stack or float".into())
}

fn layouts_cmd(c: LayoutsCmd) -> ExitCode {
    use layouts::{Bar, Change, Layout, Single};
    match c {
        LayoutsCmd::Get => layouts::get(),
        LayoutsCmd::Set { workspace, layout } => layouts::set(workspace.as_deref(), &layout),
        LayoutsCmd::Adopt { workspace, layout } => layouts::adopt(&workspace, &layout),
        LayoutsCmd::Config {
            wide,
            tall,
            other,
            single,
            dialogs,
            bar,
        } => layouts::config(Change {
            wide: wide.as_deref().map(Layout::or_tile),
            tall: tall.as_deref().map(Layout::or_tile),
            other: other.as_deref().map(Layout::or_tile),
            single: single.as_deref().and_then(Single::parse),
            dialogs,
            bar: bar.as_deref().and_then(Bar::parse),
        }),
    }
}

fn on_off(s: &str) -> Result<bool, String> {
    match s {
        "on" => Ok(true),
        "off" => Ok(false),
        _ => Err("on or off".into()),
    }
}

#[derive(Debug, Subcommand)]
enum DrivesCmd {
    /// Mount drives plugged in that may be mounted without asking, and ask
    /// for an encrypted one's passphrase (ADR 0316): JSON lines on stdout,
    /// answers on stdin (`<id> unlock <passphrase>`, `<id> no`). The shell runs it.
    Watch,
}

#[derive(Debug, Subcommand)]
enum BluetoothCmd {
    /// The pairing agent: `BlueZ`'s questions as JSON lines on stdout, the
    /// answers on stdin (`<id> yes [value]`, `<id> no`). The shell runs it.
    Agent,
}

#[derive(Subcommand, Debug)]
enum MenuCmd {
    /// Write the search keys in every language: every app's names in every
    /// language, in Latin letters and as sounds, and which Latin key types
    /// each letter of every keyboard layout. The menu runs it when the apps
    /// change and reads the file; a key never runs anything.
    Keys {
        /// Where to write (default $XDG_CACHE_HOME/simurvan/menu-keys.json;
        /// `-` prints it).
        #[arg(long)]
        out: Option<PathBuf>,
        /// Data directories holding applications/ (default the XDG ones).
        #[arg(long = "data-dir")]
        data_dirs: Vec<PathBuf>,
        /// xkeyboard-config's symbols directory.
        #[arg(long, default_value = "/usr/share/X11/xkb/symbols")]
        xkb: PathBuf,
        /// A layout variant the user types with, as LAYOUT:VARIANT (its own
        /// table, named `layout(variant)`, beside every default one).
        #[arg(long = "variant", value_parser = parse_variant)]
        variants: Vec<(String, String)>,
    },
}

#[derive(Subcommand, Debug)]
enum KeyboardCmd {
    /// Every layout, variant and layout switch this system knows, as JSON.
    List,
    /// The layouts, switch and repeat now, and the layout typing, as JSON.
    Get,
    /// Type with the next layout.
    Next,
    /// Choose the layouts (in order), the switch and the repeat: applied at
    /// once and kept in ~/.config/simurvan/input.lua. What is not given
    /// stays as it is.
    Set {
        /// `LAYOUT` or `LAYOUT:VARIANT` (`ir`, `ir:pes_keypad`), once per layout.
        #[arg(long = "layout", value_name = "LAYOUT")]
        layouts: Vec<String>,
        /// The key that switches: an xkb `grp:` option (`grp:alt_shift_toggle`).
        #[arg(long)]
        switch: Option<String>,
        /// Keys a second while held.
        #[arg(long)]
        repeat_rate: Option<u32>,
        /// Milliseconds before a held key repeats.
        #[arg(long)]
        repeat_delay: Option<u32>,
    },
}

#[derive(Debug, Subcommand)]
enum MonitorsCmd {
    /// Give each screen the scale its real size asks for, at the mode and
    /// place it has now (run by the desktop at start, when a screen is
    /// plugged in and when the config is read again). Lasts until Hyprland
    /// reads its config again.
    Apply {
        /// Print the changes; make none.
        #[arg(long)]
        dry_run: bool,
        /// A screen with a rule of the user's own, left as it is: its
        /// connector (eDP-1), desc: and the start of its description, or ""
        /// for every screen. The desktop passes one per `hl.monitor` in
        /// ~/.config/simurvan/monitors.lua.
        #[arg(long = "skip", value_name = "OUTPUT")]
        skip: Vec<String>,
    },
    /// The screens, their modes and the scales each mode takes, as JSON
    /// (the Monitors panel, ADR 0189).
    List,
    /// Try a mode and scale on one screen, or a whole layout (--layout):
    /// applied at once and put back by itself after --seconds unless
    /// `keep` comes first.
    Try {
        /// The screen's connector (eDP-1, DP-2).
        #[arg(required_unless_present = "layout")]
        output: Option<String>,
        /// WIDTHxHEIGHT@HZ, one the screen lists.
        #[arg(long, required_unless_present = "layout")]
        mode: Option<String>,
        /// One of the scales `list` gives for that mode (1, 1.25, 1.5, 2).
        #[arg(long, required_unless_present = "layout")]
        scale: Option<f64>,
        /// Every screen at once, as JSON (ADR 0254): {"main": "DP-1",
        /// "screens": [{"output", "mode", "scale", "transform", "x", "y",
        /// "enabled", "mirror", "vrr"}]}.
        #[arg(long, conflicts_with_all = ["output", "mode", "scale", "transform"])]
        layout: Option<String>,
        /// The rotation (0 normal, 1 90°, 2 180°, 3 270°); the screen's own
        /// when left out.
        #[arg(long)]
        transform: Option<u8>,
        #[arg(long, default_value_t = monitor_panel::TRIAL_SECONDS)]
        seconds: u64,
    },
    /// An external screen's own brightness over DDC/CI, as JSON (ADR
    /// 0314): the level now, or after `40`, `+5` or `-5`. Only the bus of
    /// that screen's cable is asked.
    Brightness {
        /// The screen's connector (DP-1, HDMI-A-1).
        output: String,
        #[arg(allow_hyphen_values = true)]
        value: Option<String>,
    },
    /// Set a whole layout at once and save it, with no trial (ADR 0337):
    /// the Display panel's layout choices (brightness is `monitors brightness`). Put back when it cannot be saved.
    Set {
        /// Every screen at once, as JSON, as `try --layout` takes it.
        #[arg(long)]
        layout: String,
    },
    /// Keep the change being tried: written to the panel's block of
    /// ~/.config/simurvan/monitors.lua.
    Keep,
    /// Put the change being tried back now (or after --after seconds, and
    /// only the trial --trial names).
    Revert {
        #[arg(long)]
        trial: Option<String>,
        #[arg(long, default_value_t = 0)]
        after: u64,
    },
}

#[derive(Debug, Subcommand)]
enum BootCmd {
    /// Copy the kernel files of /boot into /var/lib/simurvan/boot, so every
    /// snapshot carries the kernel that matches its modules.
    Backup,
    /// After a boot: confirm a new kernel whose trial boot came up, or
    /// record that it did not (Limine, ADR 0021; run by
    /// simurvan-boot-check.service).
    Check,
    /// Put the installed Limine on the EFI partition, the removable copy
    /// after a boot through it (run by a pacman hook; ADR 0021).
    LimineUpdate,
    /// Write Limine's menu again: Simurvan's look, and the other systems on
    /// this machine (a system installed later shows up; ADR 0023). An edit
    /// made to limine.conf by hand is kept in /etc/simurvan/boot/limine.d/
    /// first (ADR 0131).
    Config,
    /// Give a Limine option back to Simurvan: its lines go out of
    /// /etc/simurvan/boot/limine.d/ and the menu is written again (ADR 0131).
    Reset {
        /// The option, as in limine.conf (`timeout`, `verbose`).
        option: String,
    },
    /// Move this machine from systemd-boot to Limine: set up beside it,
    /// one trial boot, kept only if it comes up (ADR 0021). `--back`
    /// returns to systemd-boot.
    Migrate {
        /// Go back to systemd-boot.
        #[arg(long)]
        back: bool,
    },
    /// Before a transaction that upgrades or removes a kernel: copy every
    /// installed kernel's modules aside (run by a pacman hook; ADR 0021).
    ModulesSave,
    /// After it: put back the modules of a kernel whose package went away,
    /// for the boot entry that can still start it (run by a pacman hook).
    ModulesRestore,
}

#[derive(Debug, Subcommand)]
enum DefaultsCmd {
    /// Each kind, the app that opens it now and the installed apps that
    /// can.
    List {
        /// As JSON, for the menu's Default apps.
        #[arg(long)]
        json: bool,
    },
    /// Choose the app for a kind: every MIME type of the kind in
    /// ~/.config/mimeapps.list, the terminal in ~/.config/xdg-terminals.list.
    Set {
        /// browser, terminal, editor, files, mail, documents, images,
        /// video, music or archives.
        kind: String,
        /// The app's desktop file ID, as `list` names it.
        app: String,
    },
    /// Open the app chosen for a kind, with files or links; the terminal
    /// with --dir, --title and a command after `--`.
    Open {
        kind: String,
        /// The folder to start in (the terminal).
        #[arg(long)]
        dir: Option<PathBuf>,
        /// The window's title (the terminal).
        #[arg(long)]
        title: Option<String>,
        /// Files or links; for the terminal, the command to run.
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
    /// Start an app by its desktop file ID; one that runs in a terminal
    /// opens in the terminal chosen.
    Launch {
        app: String,
        #[arg(trailing_var_arg = true, allow_hyphen_values = true)]
        args: Vec<String>,
    },
}

#[derive(Debug, Subcommand)]
enum AppsCmd {
    /// Every app by section, with what is installed and the size of the
    /// rest.
    List {
        /// As JSON, for the menu.
        #[arg(long)]
        json: bool,
    },
    /// Install apps with the update's snapshots, health check and undo;
    /// with --package, any packages of the enabled repositories (ADR
    /// 0258). Needs root.
    Add {
        /// The names are packages, not apps of the list.
        #[arg(long)]
        package: bool,
        #[arg(required = true, value_name = "APP")]
        ids: Vec<String>,
    },
    /// Take apps out again; a package another installed app or every
    /// machine has stays. With --package, packages the person installed;
    /// Simurvan's own and one another package needs are refused. Needs
    /// root.
    Remove {
        /// The names are packages, not apps of the list.
        #[arg(long)]
        package: bool,
        #[arg(required = true, value_name = "APP")]
        ids: Vec<String>,
    },
    /// Find packages in the enabled repositories, best first (ADR 0258).
    Search {
        #[arg(required = true, value_name = "WORD")]
        words: Vec<String>,
        /// As JSON, for the menu.
        #[arg(long)]
        json: bool,
        /// At most this many results.
        #[arg(long, default_value_t = repo::LIMIT)]
        limit: usize,
    },
    /// What installing a package brings, or what removing it frees.
    Info {
        #[arg(value_name = "PACKAGE")]
        name: String,
        /// As JSON, for the menu.
        #[arg(long)]
        json: bool,
    },
    /// What you installed: packages installed on purpose that are not
    /// Simurvan's own.
    Mine {
        /// As JSON, for the menu.
        #[arg(long)]
        json: bool,
    },
    /// Read the synced databases into the search's index and the Install
    /// page's package list now, when they changed since (ADR 0362).
    Index {
        /// The machine's own, in /var/cache/simurvan (root; the pacman
        /// hook runs it after every transaction).
        #[arg(long)]
        system: bool,
    },
    /// Turn Arch's 32-bit packages ([multilib]) on for a machine that
    /// had them off (MULTILIB=off, ADR 0240). Needs root.
    Multilib {
        #[arg(value_parser = ["on"])]
        state: String,
    },
}

fn apps_cmd(c: AppsCmd) -> ExitCode {
    match c {
        AppsCmd::List { json } => apps::list(json),
        AppsCmd::Add { package: true, ids } => repo::add_packages(&ids),
        AppsCmd::Add {
            package: false,
            ids,
        } => apps::add(&ids),
        AppsCmd::Remove { package: true, ids } => repo::remove_packages(&ids),
        AppsCmd::Remove {
            package: false,
            ids,
        } => apps::remove(&ids),
        AppsCmd::Search { words, json, limit } => repo::search_cmd(&words, json, limit),
        AppsCmd::Info { name, json } => repo::info_cmd(&name, json),
        AppsCmd::Mine { json } => repo::mine_cmd(json),
        AppsCmd::Index { system } => repo::index_cmd(system),
        AppsCmd::Multilib { state: _ } => repo::multilib_cmd(),
    }
}

#[derive(Debug, Subcommand)]
enum ProjectCmd {
    /// List projects as JSON.
    List {
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Add a project (the Projects panel's New project): a `[[project]]`
    /// block appended to system.toml, checked before it is written; the
    /// rest of the file is kept as it was.
    Add {
        /// 1-32 chars of a-z, 0-9 and `-`.
        #[arg(long)]
        name: String,
        /// The project's folder; it must exist.
        path: PathBuf,
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// The git folders in home for the New project panel, as JSON: newest
    /// change first, each with its branch, when git last saw a change and
    /// the project it already is. Three folders deep at most, 400 ms at
    /// most; no git process is run (ADR 0230).
    Suggest {
        /// Where to look; HOME without it.
        #[arg(long)]
        home: Option<PathBuf>,
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// What one folder is, as JSON (as `suggest` gives each), with the
    /// folders a typed path goes on to (`next`, for Tab).
    Folder {
        path: PathBuf,
        #[arg(long)]
        file: Option<PathBuf>,
    },
}

#[derive(Debug, Subcommand)]
enum ThemeCmd {
    /// List the themes, built-in and your own (~/.config/simurvan/themes,
    /// ADR 0252); with --json, in the order the Themes room shows them,
    /// each with its words, picture and colours (ADR 0251).
    List {
        /// As JSON, for the Themes room.
        #[arg(long)]
        json: bool,
        /// With --json: the list again, one line each time a theme folder
        /// of your own comes, goes, is renamed or changes (ADR 0398); the
        /// Themes room reads it, so a folder dropped in is there at once.
        #[arg(long, requires = "json")]
        watch: bool,
    },
    /// Check themes for contrast (WCAG AA, ADR 0381): every one, or the one
    /// named. Each pair below 4.5:1 is said with the app it is drawn in,
    /// its ratio and the nearest fix in lightness only; body text at 7:1
    /// earns "high readability". What it finds is a notice, never a
    /// refusal (ADR 0399): such a theme is still worn, lifted where it
    /// does not read. Only a theme that cannot be read at all fails.
    Check {
        /// A theme's name, or a theme file's path; without it, every theme.
        theme: Option<String>,
        /// Write each fix into the theme's own theme.toml (comments kept).
        #[arg(long, requires = "theme")]
        fix: bool,
        /// With --fix: print the fixed theme.toml, write nothing.
        #[arg(long, requires = "fix")]
        dry_run: bool,
        /// Fail (exit 1) on any notice too: for a theme's author or a
        /// pull request that adds a theme.
        #[arg(long)]
        strict: bool,
        /// Also say the hints: seeds that change nothing.
        #[arg(long, short)]
        verbose: bool,
    },
    /// Write a theme's colors.toml or theme.json again as theme.toml
    /// (ADR 0381), beside it; written only once every app's file is proven
    /// the same byte for byte. The old file is left, and no longer read.
    Migrate {
        /// Your theme's name, or a theme folder.
        theme: String,
        /// Print the theme.toml, write nothing (a built-in theme too).
        #[arg(long)]
        dry_run: bool,
    },
    /// Start a theme of your own (ADR 0252, 0283, 0354): a copy of another
    /// theme in ~/.config/simurvan/themes/<name>/, named and ready to
    /// change; with --from-seed or --from-image, a theme.json grown from
    /// one colour or a picture, every colour checked for contrast.
    /// It shows in the Themes room (SUPER+SHIFT+T) at once.
    New {
        /// Its name: lowercase letters, digits and dashes, such as
        /// `forest-night`. A built-in theme's name makes yours wear over it.
        name: String,
        /// The theme to start from (sunset when not given).
        #[arg(long, default_value = "sunset", conflicts_with_all = ["from_seed", "from_image"])]
        from: String,
        /// Its name as shown; without it, made from the name.
        #[arg(long)]
        title: Option<String>,
        /// Grow the whole theme from one colour, #RRGGBB (the accent).
        #[arg(long, conflicts_with = "from_image")]
        from_seed: Option<String>,
        /// Grow the whole theme from a picture's colours (PNG or JPEG).
        #[arg(long)]
        from_image: Option<PathBuf>,
        /// With --from-seed or --from-image: dark or light (dark when not given).
        #[arg(long, default_value = "dark")]
        variant: String,
    },
    /// Wear a theme now (ADR 0354): the same as choosing it in the Themes
    /// room; the desktop changes without a restart.
    Set {
        /// A theme's name, built-in or your own.
        name: String,
    },
    /// Copy a theme into your own themes (ADR 0354) from a folder or a git
    /// repository (https:// or file://), after checking every file: data
    /// only, nothing that runs, no links. Nothing in it is run. A bare name
    /// is a community theme (ADR 0420): fetched from its author's repository
    /// at the commit the catalog checked and made a Simurvan theme; its
    /// colours, JPEG pictures and films only.
    Install {
        /// A theme folder, a git URL, or a community theme's name.
        source: String,
        /// A community theme: say what would be fetched, written and left
        /// out, and write nothing.
        #[arg(long)]
        dry_run: bool,
        /// A community theme: say `progress <done> <total>` (bytes) on
        /// stderr as it downloads, for the menu.
        #[arg(long)]
        progress: bool,
    },
    /// Move each community theme you installed to the commit the catalog
    /// lists now (ADR 0420); one you changed, or no longer listed, is kept
    /// as it is and said.
    Update {
        /// Say what would change; write nothing.
        #[arg(long)]
        dry_run: bool,
    },
    /// The community themes' catalog (ADR 0420), for the menu's "More
    /// themes": a page of it as JSON, searched, filtered and sorted, each
    /// with its readability badge and previews as kept on disk. The
    /// catalog is fetched only now, at most once an hour.
    Catalog {
        /// Words to find in the name, artist, colour or tags.
        #[arg(long, default_value = "")]
        query: String,
        /// dark or light.
        #[arg(long)]
        mode: Option<String>,
        /// stars, newest or name.
        #[arg(long, default_value = "stars")]
        sort: String,
        #[arg(long, default_value_t = 0)]
        offset: usize,
        #[arg(long, default_value_t = 60)]
        limit: usize,
        /// Use only what is kept on disk; fetch nothing.
        #[arg(long)]
        offline: bool,
        /// Fetch the page's 480 px previews not kept yet.
        #[arg(long)]
        previews: bool,
        /// Instead: fetch and keep one theme's 1200 px preview; print its path.
        #[arg(long, value_name = "NAME")]
        preview: Option<String>,
        /// The page as JSON: what it always prints; taken so a caller can
        /// say so (the menu does).
        #[arg(long)]
        json: bool,
    },
    /// Make the lock screen's still (ADR 0357): the worn theme's frame
    /// (a shader's frame the shell drew, else its picture, else its
    /// colour) as one whole PNG in ~/.local/state/simurvan/still.png;
    /// made again only when what it comes from changed. Prints its path.
    Still {
        /// A theme's name; without it, the one worn.
        #[arg(long)]
        theme: Option<String>,
        /// Print nothing.
        #[arg(long)]
        quiet: bool,
        /// Run by `theme apply` when it put the still off (ADR 0398, fast
        /// paths): once made, the lock screen's file is made to name it.
        #[arg(long, hide = true)]
        after_apply: bool,
    },
    /// Remove a theme of your own (ADR 0354); built-in themes stay.
    Remove {
        /// Your theme's name.
        name: String,
    },
    /// Render a theme for an app (hyprland, foot, fuzzel, quickshell, mako, hyprlock, nvim, gtk4,
    /// gtk3, btop, bat, fzf, lazygit, mpv, imv, lazydocker, zed, qt, qutebrowser) to stdout or
    /// --output.
    Render {
        target: String,
        /// A built-in theme; without it, `appearance.theme` from system.toml.
        #[arg(long)]
        theme: Option<String>,
        /// Write atomically to this file instead of stdout.
        #[arg(long)]
        output: Option<PathBuf>,
        /// With the Appearance page's choices on it (accent, Glass,
        /// corners, border), settled as `theme apply` wears it: how the
        /// Themes room shows a theme tried on (ADR 0378).
        #[arg(long)]
        chosen: bool,
    },
    /// Write the nineteen theme files in ~/.config (GTK 3's in
    /// ~/.local/share) where the theme's text for them changed since
    /// simurvan last wrote them (ADR 0080; run at each login). A file
    /// changed since is kept as <file>.bak when written. A running
    /// Simurvan Neovim is told to draw the new colours (ADR 0235); GTK's
    /// colour scheme and theme are set in `GSettings`, a running btop told
    /// to read its theme again (ADR 0237).
    Apply {
        /// A built-in theme; without it, `appearance.theme` from system.toml.
        #[arg(long)]
        theme: Option<String>,
        /// Write every file that differs from the theme's text, on record or
        /// not (setup-user).
        #[arg(long)]
        force: bool,
    },
    /// The login screen's accent record (ADR 0358): written as root by
    /// the pkexec helper /usr/share/simurvan/bin/greeter-accent, which
    /// `theme apply` asks; not for people to run.
    #[command(hide = true)]
    GreeterAccent {
        /// The worn theme's accent, #RRGGBB.
        accent: String,
        /// Where the record is written (tests).
        #[arg(long, hide = true, default_value = simurvan_theme::greeter_accent::DIR)]
        dir: PathBuf,
    },
    /// The one publisher of the login screen's accent (ADR 0358), started
    /// detached by `theme apply`; not for people to run.
    #[command(hide = true)]
    GreeterAccentPublish,
}

#[derive(Debug, Subcommand)]
enum ConfigCmd {
    /// Print the config path in use.
    Path {
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Validate the config without changing anything.
    Check {
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Print one key's value (`appearance.reduced_motion`), the default
    /// when the file or the key is not there.
    Get {
        key: String,
        #[arg(long)]
        file: Option<PathBuf>,
    },
    /// Write the example config. Never overwrites unless --force, and then
    /// keeps the old file as system.toml.bak.
    Init {
        #[arg(long)]
        file: Option<PathBuf>,
        #[arg(long)]
        force: bool,
    },
}

#[allow(clippy::too_many_lines)]
fn theme(t: ThemeCmd) -> ExitCode {
    match t {
        ThemeCmd::List { json, watch } => {
            if watch {
                theme_list::watch()
            } else if json {
                theme_list::once()
            } else {
                theme_list()
            }
        }
        ThemeCmd::Check {
            theme,
            fix,
            dry_run,
            strict,
            verbose,
        } => {
            let how = CheckHow { strict, verbose };
            match theme.as_deref() {
                Some(t) if fix => theme_spec::fix(t, dry_run, &|p| theme_check(Some(p), how)),
                theme => theme_check(theme, how),
            }
        }
        ThemeCmd::Migrate { theme, dry_run } => theme_spec::migrate(&theme, dry_run),
        ThemeCmd::Still {
            theme,
            quiet,
            after_apply,
        } => theme_still_cmd(theme.as_deref(), quiet, after_apply),
        ThemeCmd::New {
            name,
            from,
            title,
            from_seed,
            from_image,
            variant,
        } => match (from_seed, from_image) {
            (None, None) => theme_new(&name, &from, title.as_deref()),
            (seed, image) => theme_manifest::new_grown(
                &name,
                seed.as_deref(),
                image.as_deref(),
                &variant,
                title.as_deref(),
            ),
        },
        ThemeCmd::Set { name } => with_theme_lock(|| theme_manifest::set(&name, &apply_choice)),
        ThemeCmd::Install {
            source,
            dry_run,
            progress,
        } => install_cmd(
            &source,
            dry_run,
            progress,
            theme_manifest::install,
            theme_import::install,
        ),
        ThemeCmd::Update { dry_run } => theme_import::update(dry_run),
        ThemeCmd::Catalog {
            query,
            mode,
            sort,
            offset,
            limit,
            offline,
            previews,
            preview,
            json: _,
        } => {
            if let Some(slug) = preview {
                return theme_import::preview_cmd(&slug, offline);
            }
            let mode = match mode.as_deref() {
                None => None,
                Some("dark") => Some(simurvan_theme::Variant::Dark),
                Some("light") => Some(simurvan_theme::Variant::Light),
                Some(m) => {
                    eprintln!("error: --mode is dark or light, not {m}");
                    return ExitCode::from(EXIT_USAGE);
                }
            };
            let Some(sort) = simurvan_theme::import::catalog::Sort::from_word(&sort) else {
                eprintln!("error: --sort is stars, newest or name, not {sort}");
                return ExitCode::from(EXIT_USAGE);
            };
            theme_import::catalog_cmd(&theme_import::Ask {
                query,
                mode,
                sort,
                offset,
                limit: limit.min(500),
                offline,
                previews,
            })
        }
        ThemeCmd::Remove { name } => {
            // The theme worn now, by the same choice `theme apply` makes,
            // read before the removal changes it.
            let page = appearance_panel::configured().map(|(n, _)| n);
            let worn = worn_theme(page.as_deref(), false).ok();
            theme_manifest::remove(&name, worn.as_deref(), &|| theme_apply_cmd(None, false))
        }
        ThemeCmd::Render {
            target,
            theme,
            output,
            chosen,
        } => theme_render(&target, theme.as_deref(), output.as_deref(), chosen),
        ThemeCmd::Apply { theme, force } => theme_apply_cmd(theme.as_deref(), force),
        ThemeCmd::GreeterAccent { accent, dir } => greeter_accent_write(&accent, &dir),
        ThemeCmd::GreeterAccentPublish => {
            greeter_accent_publisher();
            ExitCode::SUCCESS
        }
    }
}

/// `simurvan monitors …`: the screens (ADR 0189, ADR 0254).
fn monitors(c: MonitorsCmd) -> ExitCode {
    match c {
        MonitorsCmd::Apply { dry_run, skip } => machine::apply(dry_run, &skip),
        MonitorsCmd::List => monitor_panel::list(),
        MonitorsCmd::Try {
            output,
            mode,
            scale,
            transform,
            layout,
            seconds,
        } => match (layout, output, mode, scale) {
            // A whole layout, or one screen.
            (Some(l), ..) => monitor_panel::try_layout(&l, seconds),
            (None, Some(o), Some(m), Some(s)) => {
                monitor_panel::try_change(&o, &m, s, transform, seconds)
            }
            _ => ExitCode::from(EXIT_USAGE),
        },
        MonitorsCmd::Brightness { output, value } => {
            shell_cmds::screen_brightness(&output, value.as_deref())
        }
        MonitorsCmd::Set { layout } => monitor_panel::set_layout(&layout),
        MonitorsCmd::Keep => monitor_panel::keep(),
        MonitorsCmd::Revert { trial, after } => monitor_panel::revert(trial.as_deref(), after),
    }
}

/// `simurvan update`, its arguments taken apart.
/// Which run `simurvan update` makes. Progress lines are a way of saying
/// a run, never a run of their own (review on #397): `--retry-pending
/// --progress` still only retries what is due.
#[derive(Debug, PartialEq, Eq)]
enum UpdateRun {
    Status,
    Recover,
    RetryPending,
    Json,
    Run,
}

fn update_run(c: &Command) -> Option<UpdateRun> {
    match c {
        Command::Update { status: true, .. } => Some(UpdateRun::Status),
        Command::Update { recover: true, .. } => Some(UpdateRun::Recover),
        Command::Update {
            retry_pending: true,
            ..
        } => Some(UpdateRun::RetryPending),
        Command::Update { json: true, .. } => Some(UpdateRun::Json),
        Command::Update { .. } => Some(UpdateRun::Run),
        _ => None,
    }
}

fn update(c: Command) -> ExitCode {
    if matches!(c, Command::Update { progress: true, .. }) {
        simurvan_system::progress::enable();
    }
    debug_assert!(update_run(&c).is_some());
    match c {
        Command::Update { status: true, .. } => sys_cmds::update_status(),
        Command::Update {
            recover: true,
            reboot_if_needed,
            ..
        } => sys_cmds::recover(reboot_if_needed),
        Command::Update {
            retry_pending: true,
            file,
            ..
        } => sys_cmds::retry_pending(file),
        Command::Update {
            json: true, file, ..
        } => sys_cmds::update_json(file),
        Command::Update {
            dry_run,
            yes,
            file,
            add,
            state_only,
            channel,
            ..
        } => {
            if let Some(name) = channel {
                // The update's own settings first (`--file` there and
                // valid): a refused update never leaves the channel
                // switched (review on #460).
                if let Err(code) = sys_cmds::check_settings(file.clone()) {
                    return code;
                }
                let code = channel::set_cmd(&name);
                if code != ExitCode::SUCCESS {
                    return code;
                }
            }
            sys_cmds::update(dry_run, yes, file, add, state_only)
        }
        _ => ExitCode::from(EXIT_USAGE),
    }
}

/// `simurvan rollback`, its arguments taken apart.
fn rollback(c: Command) -> ExitCode {
    let Command::Rollback {
        number,
        list,
        factory,
        json,
        bring_back,
        data_at,
    } = c
    else {
        return ExitCode::from(EXIT_USAGE);
    };
    sys_cmds::rollback_cmd(number, (list, factory, json), bring_back, data_at)
}

fn clip(c: ClipCmd) -> ExitCode {
    match c {
        ClipCmd::Capture { what } => clip::capture_cmd(&what),
        ClipCmd::Sweep { history } => clip::sweep_cmd(&history),
    }
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    match cli.command {
        Command::Doctor => doctor(),
        Command::Config(c) => match c {
            // Reading names the person's own file, also under sudo (HOME is
            // root's), as doctor does; init writes, and as root it would
            // leave a root-owned file in their home, so it keeps HOME's.
            ConfigCmd::Path { file } => with_path(file, simurvan_config::caller_path, |p| {
                emit(&format!("{}\n", p.display())).map_or_else(|c| c, |()| ExitCode::SUCCESS)
            }),
            ConfigCmd::Check { file } => with_path(file, simurvan_config::caller_path, |p| {
                config_check(&p, simurvan_config::caller_owner())
            }),
            ConfigCmd::Get { key, file } => with_path(file, simurvan_config::caller_path, |p| {
                config_get(&p, &key, simurvan_config::caller_owner())
            }),
            ConfigCmd::Init { file, force } => {
                with_path(file, simurvan_config::default_path, |p| {
                    config_init(&p, force)
                })
            }
        },
        Command::Theme(t) => theme(t),
        Command::Status {
            watch,
            interval,
            helper_interval,
        } => shell_cmds::status(watch, interval, helper_interval),
        Command::Wifi(c) => shell_cmds::wifi(c),
        Command::Net(c) => shell_cmds::net(c),
        Command::Brightness {
            value,
            dim,
            restore,
        } => shell_cmds::brightness(value.as_deref(), dim, restore),
        Command::PowerProfile { profile } => shell_cmds::power_profile(&profile),
        Command::PowerAuto { action } => shell_cmds::power_auto(action),
        Command::Dnd { state } => shell_cmds::dnd(state),
        Command::NightLight { state } => shell_cmds::night_light(state),
        Command::Project(c) => project(c),
        Command::Apps(c) => apps_cmd(c),
        c @ Command::Update { .. } => update(c),
        c @ Command::Rollback { .. } => rollback(c),
        Command::Boot(BootCmd::Backup) => sys_cmds::boot_backup(),
        Command::Boot(BootCmd::Check) => sys_cmds::boot_check(),
        Command::Boot(BootCmd::LimineUpdate) => sys_cmds::limine_update(),
        Command::Boot(BootCmd::Config) => sys_cmds::boot_config(),
        Command::Boot(BootCmd::Reset { option }) => sys_cmds::boot_reset(&option),
        Command::Boot(BootCmd::Migrate { back }) => sys_cmds::boot_migrate(back),
        Command::Boot(BootCmd::ModulesSave) => sys_cmds::modules_save(),
        Command::Boot(BootCmd::ModulesRestore) => sys_cmds::modules_restore(),
        Command::Machine(MachineCmd::Detect { root }) => machine::detect(&root),
        Command::Machine(MachineCmd::GpuModules { root }) => machine::gpu_modules(&root),
        Command::Machine(MachineCmd::DisplayFallback { cause, root }) => {
            machine::display_fallback(&root, &cause)
        }
        Command::Machine(MachineCmd::DisplayRetry) => machine::display_retry(),
        Command::State { check } => sys_cmds::state(check),
        Command::Monitors(c) => monitors(c),
        Command::Keyboard(c) => keyboard(c),
        Command::Menu(c) => menu(c),
        Command::Bluetooth(BluetoothCmd::Agent) => bt_agent::run(),
        Command::Drives(DrivesCmd::Watch) => drives::run(),
        Command::System(c) => system(c),
        Command::Restart(c) => restart(c),
        Command::Firmware(c) => firmware(c),
        Command::Here { show, program } => here::run(show, &program),
        Command::Clip(c) => clip(c),
        Command::Emoji(EmojiCmd::Index { layouts }) => emoji::index_cmd(&layouts),
        Command::Defaults(c) => match c {
            DefaultsCmd::List { json } => defaults::list_cmd(json),
            DefaultsCmd::Set { kind, app } => defaults::set_cmd(&kind, &app),
            DefaultsCmd::Open {
                kind,
                dir,
                title,
                args,
            } => defaults::open_cmd(&kind, dir.as_deref(), title.as_deref(), &args),
            DefaultsCmd::Launch { app, args } => defaults::launch_cmd(&app, &args),
        },
        Command::Pointer(c) => pointer(c),
        Command::Channel { cmd, json } => match cmd {
            None => channel::get_cmd(json),
            Some(ChannelCmd::Peek { name, json }) => channel::peek_cmd(&name, json),
            Some(ChannelCmd::Set { name }) => channel::set_cmd(&name),
        },
        Command::Layouts(c) => layouts_cmd(c),
        Command::Font(c) => match c {
            FontCmd::List { json } => font_panel::list(json),
            FontCmd::Current { json } => font_panel::current_cmd(json),
            FontCmd::Set { interface, mono } => {
                font_panel::set(interface.as_deref(), mono.as_deref())
            }
        },
        Command::Appearance(c) => appearance(c),
        Command::Hardware(c) => hardware(c),
    }
}

/// `simurvan hardware plan`: the plan of ADR 0042 for this machine.
fn hardware_plan(root: &Path, json: bool) -> ExitCode {
    use simurvan_install_core::hardware_plan;
    let plan = match hardware_plan::plan(root, std::env::consts::ARCH) {
        Ok(p) => p,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let text = if json {
        match serde_json::to_string_pretty(&plan) {
            Ok(j) => j + "\n",
            Err(e) => {
                eprintln!("error: {e}");
                return ExitCode::from(EXIT_FAILED);
            }
        }
    } else {
        plan.render()
    };
    // A reader that stops early is not an error; any other failed write
    // (a full disk behind a redirect) is exit 3 (audit RX-CL-6).
    emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}
/// `simurvan hardware modules`: the modules the hardware plan builds with
/// DKMS, kernel by kernel (ADR 0068 decision 3). Nothing to say without a
/// record; a record that does not read is an error.
fn hardware_modules(root: &Path) -> ExitCode {
    use simurvan_system::hardware_rows;
    use std::fmt::Write as _;
    let path = root.join(hardware_rows::RECORD.trim_start_matches('/'));
    let text = match std::fs::read_to_string(&path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("error: {}: {e}", hardware_rows::RECORD);
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let v: serde_json::Value = match serde_json::from_str(&text) {
        Ok(v) => v,
        Err(e) => {
            eprintln!("error: {}: {e}", hardware_rows::RECORD);
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let installed = hardware_rows::installed_names(root);
    let mut out = String::new();
    for r in hardware_rows::dkms_rows(root, &v, &installed) {
        let row = &r.row;
        if !r.installed {
            let when = if r.later { "later" } else { "pending" };
            let _ = writeln!(out, "waiting\t{row}\t{}\t{when}", r.modules.join(","));
            continue;
        }
        for k in &r.kernels {
            for m in &r.modules {
                let (base, rel) = (&k.pkgbase, &k.release);
                match r.gaps.iter().find(|g| &g.module == m && g.kernel == *k) {
                    Some(g) => {
                        let (what, todo) = (g.text(), g.action());
                        let _ = writeln!(out, "missing\t{row}\t{m}\t{base}\t{rel}\t{what}\t{todo}");
                    }
                    None => {
                        let _ = writeln!(out, "built\t{row}\t{m}\t{base}\t{rel}");
                    }
                }
            }
        }
        for h in &r.held {
            let _ = writeln!(
                out,
                "held\t{row}\t{}\t{}\t{}\t{}\t{}",
                h.module, h.kernel, h.release, h.why, h.todo
            );
        }
    }
    emit(&out).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan hardware check`: the plan made now against the install's
/// record (ADR 0046). With `--apply`, new rows go into the record for
/// simurvan-hardware-later. A boot is never held up or failed by it: with
/// `--apply` every problem is said and the exit is 0.
fn hardware_check(root: &Path, apply: bool) -> ExitCode {
    use simurvan_install_core::{hardware_boot, hardware_install, hardware_plan};
    let quiet_fail = |msg: String| {
        eprintln!("{msg}");
        if apply {
            ExitCode::SUCCESS
        } else {
            ExitCode::from(EXIT_FAILED)
        }
    };
    let record_path = root.join(hardware_install::RECORD.trim_start_matches('/'));
    // With --apply the record is written back: its lock from the read to
    // the write, so an update's record_held/record_modules and this check
    // never write over each other's change (audit, root boundaries). Each
    // holds it for milliseconds; a holder past a short wait is refused.
    let _held = if apply {
        match simurvan_system::hardware_rows::lock_record(root) {
            Ok(l) => Some(l),
            Err(e) => return quiet_fail(format!("error: {e}")),
        }
    } else {
        None
    };
    let text = match std::fs::read_to_string(&record_path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            say!(
                "no hardware plan record ({}): installed before ADR 0042, or not by Simurvan's installer; nothing to compare",
                hardware_install::RECORD
            );
            return ExitCode::SUCCESS;
        }
        Err(e) => return quiet_fail(format!("error: {}: {e}", hardware_install::RECORD)),
    };
    let parsed = serde_json::from_str::<serde_json::Value>(&text);
    let table = match hardware_plan::Table::embedded() {
        Ok(t) => t,
        Err(e) => return quiet_fail(format!("error: {e}")),
    };
    let plan = hardware_plan::plan_for(&table, &hardware_plan::facts(root, std::env::consts::ARCH));
    let installed = hardware_boot::installed(root);
    let mut record = match parsed {
        Ok(v) => v,
        Err(e) => {
            let damage = hardware_install::damage(&text, &e);
            if !apply {
                eprintln!(
                    "error: {} is damaged ({damage}): the hardware this machine needs is neither recorded nor installed while it is; nothing changed (sudo simurvan hardware check --apply makes it again, as the next boot does)",
                    hardware_install::RECORD
                );
                return ExitCode::from(EXIT_FAILED);
            }
            return rebuild_hardware_record(
                root,
                &record_path,
                &text,
                &damage,
                &table,
                plan,
                &installed,
            );
        }
    };
    let found = match hardware_boot::compare(&table, &plan, &record, &installed) {
        Ok(f) => f,
        Err(e) => {
            return quiet_fail(format!(
                "error: {}: {e}; nothing changed",
                hardware_install::RECORD
            ));
        }
    };
    // Without --apply the report is the product; at boot, for the journal.
    if let Err(code) = emit_or_say(!apply, &found.render(&installed)) {
        return code;
    }
    let waiting = found.waiting(&installed);
    let settings = found.settings_only(&installed);
    if !apply || !found.changes() {
        return ExitCode::SUCCESS;
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let written = hardware_boot::merge(&mut record, &found, now).and_then(|()| {
        let mut out = serde_json::to_string_pretty(&record).map_err(|e| e.to_string())?;
        out.push('\n');
        // Synced before and after the rename: it runs at every boot, and a
        // record a power cut leaves empty stops the hardware part for good.
        write_atomic(&record_path, out.as_bytes(), false)
            .map(|_| ())
            .map_err(|e| e.to_string())
    });
    if let Err(e) = written {
        return quiet_fail(format!(
            "error: {} could not be written ({e}); nothing changed",
            hardware_install::RECORD
        ));
    }
    say!("recorded in {}", hardware_install::RECORD);
    hand_to_hardware_later(root, &waiting, &settings);
    ExitCode::SUCCESS
}

/// After `hardware check --apply` recorded new rows: what waits for
/// simurvan-hardware-later, which is started when anything does.
fn hand_to_hardware_later(root: &Path, waiting: &[String], settings: &[String]) {
    if waiting.is_empty() && settings.is_empty() {
        return;
    }
    if !waiting.is_empty() {
        say!(
            "waiting for a network: {} (simurvan-hardware-later installs them; the desktop says what is missing)",
            waiting.join(" ")
        );
    }
    if !settings.is_empty() {
        say!(
            "settings to apply: {} (nothing to install; simurvan-hardware-later applies them with simurvan update --state-only)",
            settings.join(" ")
        );
    }
    start_hardware_later(root);
}

/// Enables simurvan-hardware-later.timer for the boots to come and starts
/// it for this one, on the running system only (`root` is `/`); no reload
/// of systemd's units at boot (the timer's unit is already known).
fn start_hardware_later(root: &Path) {
    const TIMER: &str = "simurvan-hardware-later.timer";
    if root != Path::new("/") {
        return;
    }
    for args in [
        ["enable", "--no-reload", TIMER],
        ["start", "--no-block", TIMER],
    ] {
        match std::process::Command::new("systemctl").args(args).status() {
            Ok(st) if st.success() => {}
            other => eprintln!("warning: systemctl {} failed: {other:?}", args.join(" ")),
        }
    }
}

/// A damaged hardware-plan record at boot (audit CR-06, ADR 0067): the
/// damaged text is kept beside it (`.damaged`, or `.damaged-<seconds>`
/// when one is already kept), then the record is made again from the
/// hardware found now and what is installed, each file written whole
/// (synced, renamed, directory synced). Until the new record is in place
/// the damaged one stays, so a cut in between makes the next boot try
/// again. Always the failed exit: the unit shows as failed, and doctor
/// says the record was made again.
fn rebuild_hardware_record(
    root: &Path,
    record_path: &Path,
    text: &str,
    damage: &str,
    table: &simurvan_install_core::hardware_plan::Table,
    plan: simurvan_install_core::hardware_plan::Plan,
    installed: &std::collections::BTreeSet<String>,
) -> ExitCode {
    use simurvan_install_core::{hardware_boot, hardware_install};
    let rec = hardware_install::RECORD;
    let said = format!(
        "error: {rec} is damaged ({damage}): the hardware this machine needs was neither recorded nor installed while it was"
    );
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let mut kept = record_path.as_os_str().to_owned();
    kept.push(hardware_install::DAMAGED_SUFFIX);
    let mut kept = PathBuf::from(kept);
    if kept.exists() {
        let mut k = kept.into_os_string();
        k.push(format!("-{now}"));
        kept = PathBuf::from(k);
    }
    if let Err(e) = write_atomic(&kept, text.as_bytes(), false) {
        eprintln!(
            "{said}; it could not be kept as {} ({e}), so it was not made again; nothing changed",
            kept.display()
        );
        return ExitCode::from(EXIT_FAILED);
    }
    let kept_name = kept
        .file_name()
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default();
    let why = format!(
        "{rec} was damaged ({damage}) and made again at boot from the hardware found and the packages installed; the damaged one is kept as {kept_name}"
    );
    let d = hardware_boot::rebuild(table, plan, std::env::consts::ARCH, installed, &why);
    if let Err(e) = write_atomic(record_path, d.to_json().as_bytes(), false) {
        eprintln!(
            "{said}; kept as {}; it could not be made again ({e}); the next boot tries again",
            kept.display()
        );
        return ExitCode::from(EXIT_FAILED);
    }
    eprintln!(
        "{said}; made again from this machine's hardware and installed packages, the damaged one kept as {} (sudo simurvan doctor says more)",
        kept.display()
    );
    if !d.later.is_empty() {
        say!(
            "waiting for a network: {} (simurvan-hardware-later installs them; the desktop says what is missing)",
            d.later.join(" ")
        );
        start_hardware_later(root);
    }
    ExitCode::from(EXIT_FAILED)
}

/// A theme by name as it is worn (ADR 0354, 0381): one's own first, worn
/// even when it fails the check unless system.toml's `theme.strict` says
/// otherwise.
fn resolve(name: &str) -> Option<Result<simurvan_theme::Resolved, simurvan_theme::ThemeError>> {
    simurvan_theme::resolve_with(name, theme_spec::strict())
}

fn load_theme(name: &str) -> Result<simurvan_theme::Theme, ExitCode> {
    match resolve(name) {
        Some(Ok(r)) => {
            // A broken theme of one's own over a built-in (ADR 0354): the
            // built-in one is worn, and why is said here and kept for the
            // shell to show. One that reads but fails the check is worn,
            // with a notice naming its worst pair (ADR 0381).
            theme_manifest::note(name, r.own_error.as_deref(), r.notice.as_deref());
            Ok(r.theme)
        }
        Some(Err(e)) => {
            eprintln!("error: theme {name} is broken: {e}");
            Err(ExitCode::from(EXIT_FAILED))
        }
        None => {
            let names = all_theme_names();
            eprintln!("error: unknown theme `{name}` (have: {})", names.join(", "));
            Err(ExitCode::from(EXIT_USAGE))
        }
    }
}

/// Every theme's name, in the Themes room's order: the built-in ones, the
/// installed ones, then the person's own (ADR 0418, [`simurvan_theme::Roots`]).
fn all_theme_names() -> Vec<String> {
    simurvan_theme::Roots::here().names()
}

/// `simurvan theme list`: every theme [`simurvan_theme::Roots`] names, in
/// the room's order. One's own of a shipped theme's name wears over it
/// (ADR 0354, 0418) and one's own is marked as theirs; an installed theme
/// or one's own that does not read is said and left out, never stopping
/// the list; a built-in one that does not read is a broken build.
fn theme_list() -> ExitCode {
    let roots = simurvan_theme::Roots::here();
    for name in roots.names() {
        let builtin = simurvan_theme::is_builtin(&name);
        let shipped = roots.ships(&name);
        let (t, mark) = match roots.resolve(&name, theme_spec::strict()) {
            Some(Ok(r)) => {
                if let Some(why) = &r.own_error {
                    let kind = if builtin { "built-in" } else { "installed" };
                    eprintln!("warning: your {name} is not used, the {kind} one is:\n{why}");
                }
                let mark = if !shipped {
                    "\tyours".to_owned()
                } else if r.over_builtin {
                    simurvan_theme::shipped_in(Some(&roots.share), &name)
                        .and_then(Result::ok)
                        .map(|b| format!("\tyours, over {}", b.display_name))
                        .unwrap_or_default()
                } else {
                    String::new()
                };
                (r.theme, mark)
            }
            Some(Err(e)) if builtin => {
                eprintln!("error: theme {name} is broken: {e}");
                return ExitCode::from(EXIT_FAILED);
            }
            Some(Err(e)) => {
                eprintln!("warning: theme {name} is not offered: {e}");
                continue;
            }
            None => continue,
        };
        if let Err(code) = emit(&format!(
            "{name}\t{:?}\t{}{mark}\n",
            t.variant, t.display_name
        )) {
            return code;
        }
    }
    if let Some(d) = &roots.own {
        for n in simurvan_theme::misnamed_in(d) {
            eprintln!(
                "hint: {n}/ is not used: a theme folder's name is a lowercase letter, then lowercase letters, digits or dashes (at most 32), such as forest-night"
            );
        }
    }
    ExitCode::SUCCESS
}

/// One theme as the Themes room draws its card.
pub(crate) fn theme_card(t: &simurvan_theme::Theme) -> serde_json::Value {
    let mut card = theme_card_colours(t);
    // A community theme (ADR 0420): its section, source line and credits,
    // and whether the catalog still lists it. Nothing else differs.
    if let Some(o) = t.dir.as_deref().and_then(simurvan_theme::import::origin_of) {
        use simurvan_theme::import::source;
        card["community"] = serde_json::json!({
            "section": source::LABEL,
            "source": source::SOURCE,
            "author": o.author,
            "author_url": o.author_url,
            "repo": o.repo,
            "license": o.license.clone().unwrap_or_else(|| source::NO_LICENCE.to_owned()),
            "slug": o.slug,
            "listed": theme_import::listed(&o.slug),
        });
    } else {
        card["community"] = serde_json::Value::Null;
    }
    card
}

fn theme_card_colours(t: &simurvan_theme::Theme) -> serde_json::Value {
    let c = &t.colors;
    let hex = |x: simurvan_theme::Rgb| format!("#{}", x.hex());
    serde_json::json!({
        "name": t.name,
        "display_name": t.display_name,
        "description": t.description.clone().unwrap_or_default(),
        "own": t.dir.is_some(),
        "variant": match t.variant {
            simurvan_theme::Variant::Dark => "dark",
            simurvan_theme::Variant::Light => "light",
        },
        "wallpaper": t.wallpaper_path(),
        "preview": t.preview,
        // The theme's own pictures, for the wallpaper changer (ADR 0405).
        "pictures": t.picture_paths(),
        "high_readability": simurvan_theme::readability::high_readability(t),
        "colors": {
            "base": hex(c.base),
            "surface": hex(c.surface),
            "raised": hex(c.raised),
            "border": hex(c.border),
            "text": hex(c.text),
            "muted": hex(c.muted),
            "accent": hex(c.accent),
            // The rest of the palette strip on the switcher's cards (ADR 0404).
            "turquoise": hex(c.turquoise),
            "success": hex(c.success),
            "warning": hex(c.warning),
            "danger": hex(c.danger),
        },
    })
}

/// How `theme check` reports (ADR 0399).
#[derive(Debug, Clone, Copy, Default)]
struct CheckHow {
    /// A notice fails the check too (exit 1).
    strict: bool,
    /// Hints are said as well (seeds that change nothing).
    verbose: bool,
}

/// Check every theme, built-in and the person's own, or the one named (a
/// name, or a theme file's path: ADR 0252). What it finds is said as a
/// notice (ADR 0399): the exit is 1 only for a theme that cannot be read,
/// or, with `strict`, for any notice.
fn theme_check(only: Option<&str>, how: CheckHow) -> ExitCode {
    let mut failed = false;
    let mut noticed = false;
    let ffmpeg = std::cell::OnceCell::new();
    let names = match only {
        Some(n) => vec![n.to_owned()],
        None => all_theme_names(),
    };
    for name in names {
        let is_file = Path::new(&name)
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("toml") || e.eq_ignore_ascii_case("json"));
        let t = if is_file || name.contains('/') || Path::new(&name).is_dir() {
            match theme_from_path(Path::new(&name)) {
                Ok(t) => t,
                Err(code) => return code,
            }
        } else if let Some(own) = simurvan_theme::own_dir()
            .and_then(|d| simurvan_theme::own_in(&d, simurvan_theme::canonical(&name)))
        {
            // One's own is checked as it is, never through the fallback
            // that wears the built-in in its place (ADR 0354).
            match own {
                Ok(t) => t,
                Err(e) => {
                    eprintln!("error: {e}");
                    if only.is_some() {
                        return ExitCode::from(EXIT_FAILED);
                    }
                    failed = true;
                    continue;
                }
            }
        } else {
            match load_theme(&name) {
                Ok(t) => t,
                Err(code) => {
                    if only.is_some() {
                        return code;
                    }
                    failed = true;
                    continue;
                }
            }
        };
        let name = t.name.clone();
        // What the folder holds that the theme does not use (ADR 0398).
        if let Some(dir) = t.dir.as_deref().filter(|d| d.is_dir()) {
            for h in simurvan_theme::passed_over(dir) {
                eprintln!("hint: {name}: {h}");
            }
        }
        // Every pair below 4.5:1, where it is drawn and its nearest fix
        // (ADR 0381); seeds that do nothing, on stderr.
        let (said, passes) = theme_spec::said(&t);
        theme_spec::warnings(&t, how.verbose);
        let badge = theme_spec::badge(&t);
        // A theme with films: proven gapless when ffmpeg is here, said to
        // be skipped when it is not, never ok unchecked (ADR 0357).
        let outcome = theme_films::check(&t, ffmpeg.get_or_init(theme_films::Ff::find).as_ref());
        let (films, films_failed) = theme_films::said(&name, &outcome);
        let mut text = if passes && theme_films::ok_line(&outcome) {
            format!("{name}: ok{badge}\n")
        } else if passes && !films_failed {
            // Colours pass, films unchecked: said so, never `ok`.
            format!("{name}: colours ok{badge}\n")
        } else if passes {
            noticed = true;
            String::new()
        } else {
            noticed = true;
            said
        };
        if let Some(f) = films {
            text.push_str(&f);
            text.push('\n');
        }
        if let Err(code) = emit(&text) {
            return code;
        }
    }
    if noticed && !how.strict {
        // Worn all the same, lifted where it does not read (ADR 0399).
        eprintln!(
            "note: a theme with notices is still worn; Simurvan lifts what does not read (`--fix` writes it into the theme, `--strict` fails on notices)"
        );
    }
    if failed || (noticed && how.strict) {
        ExitCode::from(EXIT_FAILED)
    } else {
        ExitCode::SUCCESS
    }
}

/// A theme read as it is, wherever it is (ADR 0252, 0283, 0381): a theme's
/// folder (the folder a pull request adds to themes/), its `theme.toml`,
/// `theme.json` or `colors.toml` (read with its folder), or a single file
/// of one's own from before.
fn theme_from_path(path: &Path) -> Result<simurvan_theme::Theme, ExitCode> {
    let in_folder = path.file_name().is_some_and(|f| {
        f == simurvan_theme::THEME_FILE
            || f == simurvan_theme::COLORS_FILE
            || f == simurvan_theme::manifest::MANIFEST_FILE
    });
    let folder = if path.is_dir() {
        Some(path.to_path_buf())
    } else if in_folder {
        path.parent().map(|p| {
            if p.as_os_str().is_empty() {
                PathBuf::from(".")
            } else {
                p.to_path_buf()
            }
        })
    } else {
        None
    };
    if let Some(folder) = folder {
        let folder = folder.canonicalize().unwrap_or(folder);
        return simurvan_theme::Theme::from_folder(&folder).map_err(|e| {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        });
    }
    let text = std::fs::read_to_string(path).map_err(|e| {
        eprintln!("error: {}: {e}", path.display());
        ExitCode::from(EXIT_USAGE)
    })?;
    simurvan_theme::Theme::from_toml_str(&text).map_err(|e| {
        eprintln!("error: {}: {e}", path.display());
        ExitCode::from(EXIT_FAILED)
    })
}

/// `simurvan theme new` (ADR 0252, 0283): another theme's `colors.toml`,
/// named for the new one, written once as `<name>/colors.toml` in the
/// person's own folder; never over a theme that is there. A built-in
/// theme's picture comes along by name; an own theme's pictures are copied.
fn theme_new(name: &str, from: &str, title: Option<&str>) -> ExitCode {
    if !simurvan_theme::own_name_ok(name) {
        eprintln!(
            "error: `{name}` cannot be a theme's name: a lowercase letter, then lowercase letters, digits or dashes (at most 32), and not a built-in theme's name"
        );
        return ExitCode::from(EXIT_USAGE);
    }
    if let Some(words) = title
        && let Err(why) =
            simurvan_theme::safe::words_ok(words, simurvan_theme::safe::MAX_DISPLAY_NAME)
    {
        eprintln!("error: --title {why}");
        return ExitCode::from(EXIT_USAGE);
    }
    let Some(dir) = simurvan_theme::own_dir() else {
        eprintln!("error: no HOME or XDG_CONFIG_HOME to keep your themes in");
        return ExitCode::from(EXIT_FAILED);
    };
    let base = match load_theme(from) {
        Ok(t) => t,
        Err(code) => return code,
    };
    // A theme read from theme.toml is copied as theme.toml (ADR 0381); one
    // from theme.json as theme.json (ADR 0354, Greptile on #414); one from
    // colors.toml as colors.toml.
    let (file, text) = if base.spec.is_some() {
        match own_theme_text(&base, name, title) {
            Ok(t) => (simurvan_theme::THEME_FILE, t),
            Err(e) => {
                eprintln!("error: {e}");
                return ExitCode::from(EXIT_FAILED);
            }
        }
    } else if let Some(m) = &base.manifest {
        let mut m = (**m).clone();
        name.clone_into(&mut m.name);
        m.display_name = shown_name(name, title);
        (simurvan_theme::manifest::MANIFEST_FILE, m.to_json())
    } else {
        match own_theme_text(&base, name, title) {
            Ok(t) => (simurvan_theme::COLORS_FILE, t),
            Err(e) => {
                eprintln!("error: {e}");
                return ExitCode::from(EXIT_FAILED);
            }
        }
    };
    // Staged whole, then renamed into place: never half a theme, never
    // over one that is there (ADR 0354).
    let placed = theme_manifest::place(&dir, name, &|folder| {
        std::fs::write(folder.join(file), &text).map_err(|e| format!("{file}: {e}"))?;
        copy_own_files(&base, folder)
    });
    let folder = match placed {
        Ok(f) => f,
        Err(code) => return code,
    };
    match emit(&format!(
        "{}\nChange its colours, then `simurvan theme check {name}`; it is in the Themes room (SUPER+SHIFT+T) now.\n",
        folder.join(file).display()
    )) {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

/// What else an own theme holds comes along with its colours (ADR 0283,
/// Greptile on #337): its pictures, in their order and with their names; a
/// picture its file names beside it; and its checked `override/` files.
/// A file that cannot be copied fails the copy, so the staged theme is
/// thrown away rather than kept without it (review on #414).
fn copy_own_files(base: &simurvan_theme::Theme, folder: &Path) -> Result<(), String> {
    let Some(dir) = &base.dir else {
        return Ok(());
    };
    let copy = |from: &Path, to: &Path| {
        to.parent()
            .map_or(Ok(()), std::fs::create_dir_all)
            .and_then(|()| std::fs::copy(from, to).map(|_| ()))
            .map_err(|e| format!("{} was not copied: {e}", from.display()))
    };
    for p in &base.pictures {
        let from = Path::new(p);
        copy(
            from,
            &folder
                .join("wallpapers")
                .join(from.file_name().unwrap_or_default()),
        )?;
    }
    if base.pictures.is_empty()
        && let Some(w) = &base.wallpaper
    {
        let beside = dir.join(w);
        if beside.is_file() {
            copy(&beside, &folder.join(w))?;
        }
    }
    // The theme's films come along under install's rules (ADR 0357): each
    // a regular file inside the folder, its body the container its ending
    // says, within its cap; the manifest is copied as it is, so its names
    // still find them.
    for rel in simurvan_theme::install::film_files(dir)? {
        simurvan_theme::install::copy_file(dir, folder, &rel)?;
    }
    for (target, text) in &base.overrides {
        let Some((_, file)) = simurvan_theme::OVERRIDABLE
            .iter()
            .find(|(t, _)| t == target)
        else {
            continue;
        };
        let to = folder.join("override").join(file);
        std::fs::create_dir_all(folder.join("override"))
            .and_then(|()| std::fs::write(&to, text))
            .map_err(|e| format!("{} was not written: {e}", to.display()))?;
    }
    Ok(())
}

/// A theme's name as shown: the words given, else its name's words, each
/// with a capital ("forest-night" is "Forest Night").
fn shown_name(name: &str, title: Option<&str>) -> String {
    title.map_or_else(
        || {
            name.split('-')
                .map(|w| {
                    let mut c = w.chars();
                    c.next()
                        .map(|f| f.to_ascii_uppercase().to_string() + c.as_str())
                        .unwrap_or_default()
                })
                .collect::<Vec<_>>()
                .join(" ")
        },
        str::to_owned,
    )
}

/// A TOML basic string of `v`, its control characters left out.
fn toml_quote(v: &str) -> String {
    let inner: String = v
        .chars()
        .filter(|c| !c.is_control())
        .flat_map(|c| match c {
            '"' => vec!['\\', '"'],
            '\\' => vec!['\\', '\\'],
            c => vec![c],
        })
        .collect();
    format!("\"{inner}\"")
}

/// Whether a theme's text has a line setting `key`.
fn has_key(src: &str, key: &str) -> bool {
    src.lines()
        .any(|l| l.split('=').next().unwrap_or("").trim() == key)
}

/// The text of a new theme of one's own: the base theme's own file with
/// the new name, its name as shown and a line of words for it; the rest,
/// colours and comments, as the base has them.
fn own_theme_text(
    base: &simurvan_theme::Theme,
    name: &str,
    title: Option<&str>,
) -> Result<String, String> {
    use std::fmt::Write as _;
    // One's own file first: an own theme may carry a built-in's name and
    // wear over it (ADR 0354), so the name alone does not say which.
    let own = base
        .dir
        .as_ref()
        .and(base.source.as_ref())
        .and_then(|p| std::fs::read_to_string(p).ok());
    let src = own
        .or_else(|| {
            simurvan_theme::BUILTIN
                .iter()
                .find(|(n, _)| *n == base.name)
                .map(|(_, s)| (*s).to_owned())
        })
        .ok_or_else(|| format!("cannot read theme {}'s file", base.name))?;
    let shown = shown_name(name, title);
    let quote = toml_quote;
    let words = quote(&format!("My own, from {}", base.display_name));
    // A built-in theme's picture comes along by its name (`sunset.jpg`),
    // found in its theme's installed folder (ADR 0283, 0400), as its
    // folder is not copied.
    let picture = (base.dir.is_none() && base.wallpaper.is_none())
        .then(|| base.pictures.first())
        .flatten()
        .and_then(|p| simurvan_theme::background::picture_stem(p))
        .map(|stem| format!("{stem}.jpg"));
    let mut described = false;
    let mut out = format!(
        "# {shown}: your own theme (ADR 0252), started from {}.\n# Each colour is a role, not a place: docs/THEMES.md says what each one\n# colours and the contrast it needs. `simurvan theme check {name}` checks it.\n",
        base.display_name
    );
    let mut header_done = false;
    for line in src.lines() {
        let key = line.split('=').next().unwrap_or("").trim();
        if !header_done && line.starts_with('#') {
            continue;
        }
        header_done = true;
        match key {
            "name" => {
                let _ = writeln!(out, "name = {}", quote(name));
                // A theme.toml may leave display_name out (ADR 0381): the
                // copy's own name, the title asked for, is written here.
                if !has_key(&src, "display_name") {
                    let _ = writeln!(out, "display_name = {}", quote(&shown));
                    if !has_key(&src, "description") {
                        let _ = writeln!(out, "description = {words}");
                        described = true;
                    }
                }
            }
            "display_name" => {
                let _ = writeln!(out, "display_name = {}", quote(&shown));
                if !has_key(&src, "description") {
                    let _ = writeln!(out, "description = {words}");
                    described = true;
                }
            }
            "description" if !described => {
                let _ = writeln!(out, "description = {words}");
                described = true;
            }
            "variant" => {
                out.push_str(line);
                out.push('\n');
                if let Some(p) = &picture {
                    let _ = writeln!(out, "wallpaper = {}", quote(p));
                }
            }
            _ => {
                out.push_str(line);
                out.push('\n');
            }
        }
    }
    // Edited line by line the base keeps its comments; a value over
    // several lines cannot be, so then the file is written from its table.
    let names_it = |text: &str| {
        if base.spec.is_some() {
            simurvan_theme::spec::parse(text).is_ok_and(|t| t.name == name)
        } else {
            simurvan_theme::Theme::from_toml_str(text).is_ok_and(|t| t.name == name)
        }
    };
    if names_it(&out) {
        return Ok(out);
    }
    let plain = simurvan_theme::retitled(
        &src,
        name,
        &shown,
        &format!("My own, from {}", base.display_name),
    )
    .map_err(|e| e.to_string())?;
    let plain = match &picture {
        Some(p) => simurvan_theme::with_key(&plain, "wallpaper", p).map_err(|e| e.to_string())?,
        None => plain,
    };
    if names_it(&plain) {
        Ok(plain)
    } else {
        Err(format!("cannot copy theme {}'s file", base.name))
    }
}

/// The theme system.toml asks for (`appearance.theme`, ADR 0064), or the
/// default theme when there is no system.toml. A system.toml that is not
/// valid is said, never rendered as the default.
fn configured_theme() -> Result<String, ExitCode> {
    let Some(path) = simurvan_config::default_path().filter(|p| p.exists()) else {
        return Ok(simurvan_config::Appearance::default().theme);
    };
    match simurvan_config::load(&path) {
        Ok(loaded) => Ok(loaded.config.appearance.theme),
        Err(ConfigError::Invalid { diagnostics, .. }) => {
            for d in diagnostics.iter().filter(|d| d.severity == Severity::Error) {
                eprintln!("{}: {d}", path.display());
            }
            eprintln!("error: no theme rendered; fix it (simurvan config check) or pass --theme");
            Err(ExitCode::from(EXIT_FAILED))
        }
        Err(e) => {
            eprintln!("error: {e}; no theme rendered");
            Err(ExitCode::from(EXIT_FAILED))
        }
    }
}

/// Whether the person asked for reduced motion (ADR 0135): in the session
/// (`SIMURVAN_REDUCED_MOTION=1`) or in their config. A config that cannot
/// be read counts as not asked; `configured_theme` reports it.
fn reduced_motion() -> bool {
    std::env::var_os("SIMURVAN_REDUCED_MOTION").is_some_and(|v| v == "1")
        || simurvan_config::default_path()
            .filter(|p| p.exists())
            .and_then(|p| simurvan_config::load(&p).ok())
            .is_some_and(|l| l.config.appearance.reduced_motion)
}

fn theme_render(
    target: &str,
    theme: Option<&str>,
    output: Option<&Path>,
    chosen: bool,
) -> ExitCode {
    let Some(target) = simurvan_theme::render::Target::from_name(target) else {
        let names: Vec<&str> = simurvan_theme::render::Target::ALL
            .iter()
            .map(|t| t.name())
            .collect();
        eprintln!(
            "error: unknown target `{target}` (have: {})",
            names.join(", ")
        );
        return ExitCode::from(EXIT_USAGE);
    };
    let theme = match theme {
        Some(name) => name.to_owned(),
        None => match configured_theme() {
            Ok(name) => name,
            Err(code) => return code,
        },
    };
    let t = match load_theme(&theme) {
        Ok(t) => t,
        Err(code) => return code,
    };
    // Tried on in the Themes room: the colours it will be worn in once
    // kept, the page's choices on it and settled (Greptile on #465).
    let t = match appearance_panel::configured() {
        Some((_, c)) if chosen => appearance_panel::dress(t, &c),
        _ => t,
    };
    // The text `theme apply` writes for this person (audit RX-UI-12), the
    // lock screen naming this person's still (ADR 0357).
    let still = lock_still_path(&t.name);
    let text = simurvan_theme::render::for_person_with_still(
        &t,
        target,
        reduced_motion(),
        still.as_deref(),
    );
    match output {
        None => emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS),
        Some(path) => match write_atomic(path, text.as_bytes(), false) {
            Ok(_) => ExitCode::SUCCESS,
            Err(e) => {
                eprintln!("error: could not write {}: {e}", path.display());
                ExitCode::from(EXIT_IO)
            }
        },
    }
}

/// `simurvan theme apply` (ADR 0080): the theme and every target's text are
/// made before any file is written, so an unknown theme or an invalid
/// system.toml writes nothing.
fn appearance(c: AppearanceCmd) -> ExitCode {
    match c {
        AppearanceCmd::Get => appearance_panel::get(),
        AppearanceCmd::Tick => with_theme_lock(|| appearance_panel::tick(&apply_choice)),
        AppearanceCmd::Set {
            theme,
            by_hour,
            day_from,
            night_from,
            accent,
            border,
            gaps,
            text,
            edge,
            wallpaper,
            glass,
            rounded,
        } => with_theme_lock(|| {
            appearance_panel::set(
                appearance_panel::Change {
                    theme,
                    by_hour: by_hour.map(|v| v == "on"),
                    day_from,
                    night_from,
                    accent,
                    border,
                    gaps,
                    text,
                    edge,
                    wallpaper,
                    glass,
                    rounded,
                },
                &apply_choice,
            )
        }),
    }
}

/// Every target's text for this person (ADR 0080), the lock screen's
/// showing the still made for `t` in `state` first (ADR 0357); when the
/// still cannot be made the lock screen shows the picture, as before.
/// With `true` when the still is to be made after the apply, off the way
/// to the new theme ([`still_later`]; ADR 0398, fast paths).
fn person_texts(
    t: &simurvan_theme::Theme,
    state: &Path,
    reduced: bool,
) -> (Vec<(simurvan_theme::render::Target, String)>, bool) {
    // A still that would decode a picture is made after the apply, in a
    // process of its own (ADR 0398, fast paths): the theme is worn at
    // once, and until the still is there the lock screen names the
    // picture itself, as it does when no still can be made. Anything
    // cheaper (a frame of the shell's, the colour, a still already made)
    // is made here, as before.
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    let cache = theme_still::cache_dir(env("XDG_CACHE_HOME"), env("HOME"));
    let later = theme_still::would_decode(t, cache.as_deref(), state);
    // The stable path once the still is made, as `theme render` then says
    // it too; when it cannot be made, an old one is thrown away and the
    // lock screen shows the picture, as before (review on #416).
    if !later && let Err(why) = make_still(t, state) {
        eprintln!("warning: the lock screen's still was not made: {why}; it shows the picture");
        theme_still::forget(state);
    }
    // Put off, the still kept is not this theme's as it is now (a theme of
    // the same name whose picture changed): the picture is named until the
    // new still is made (Greptile on #486).
    let still = (!later)
        .then(|| theme_still::usable_for(state, &t.name))
        .flatten()
        .map(|p| p.display().to_string());
    let texts = simurvan_theme::render::Target::ALL
        .into_iter()
        .map(|target| {
            (
                target,
                simurvan_theme::render::for_person_with_still(t, target, reduced, still.as_deref()),
            )
        })
        .collect();
    (texts, later)
}

/// Make the worn theme's still for the lock screen after an apply, in a
/// process of its own at a low priority (ADR 0398, fast paths): `simurvan
/// theme still --quiet --after-apply --theme <theme>`: the still of the
/// theme this apply wore (named or not; Greptile on #486), written only
/// while the lock screen's file is still what the apply wrote for it, then
/// named there ([`lock_screen_names_still`]). Never
/// waited on: the apply is done, and a still that is not made leaves the
/// lock screen on the picture.
fn still_later(theme: &str) {
    use std::os::unix::process::CommandExt as _;
    use std::process::{Command, Stdio};
    let Ok(exe) = std::env::current_exe() else {
        return;
    };
    let quiet = |c: &mut Command| {
        c.args([
            "theme",
            "still",
            "--quiet",
            "--after-apply",
            "--theme",
            theme,
        ])
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        // Its own process group: a shell that stops the process that
        // ran the apply leaves the still to be made.
        .process_group(0);
    };
    let mut nice = Command::new("nice");
    nice.args(["-n", "10"]).arg(&exe);
    quiet(&mut nice);
    if nice.spawn().is_err() {
        let mut plain = Command::new(&exe);
        quiet(&mut plain);
        let _ = plain.spawn();
    }
}

/// The lock screen's file, as written by an apply that put the still off
/// (ADR 0398, fast paths), made to name the still now that it is there, so
/// the lock screen shows the small PNG and not the picture it is made
/// from. Only when the file is still exactly what that apply wrote for
/// `t`; the caller holds the apply lock, so a theme or a choice worn since
/// is never touched. The record of what simurvan wrote is written with it
/// (Greptile on #486), so the next apply never takes this file for one the
/// person changed.
fn lock_screen_names_still(t: &simurvan_theme::Theme, dirs: &theme_apply::Dirs) {
    let Some(still) = theme_still::usable_for(&dirs.state, &t.name) else {
        return;
    };
    let (written, now) = lock_screen_texts(t, Some(&still.display().to_string()));
    if let Err(e) = theme_apply::rewrite(
        simurvan_theme::render::Target::Hyprlock,
        &written,
        &now,
        dirs,
        &|p, b| write_atomic(p, b, false).map(|_| ()),
    ) {
        eprintln!("warning: the lock screen's file was not written again: {e}");
    }
}

/// The lock screen's file for `t` as an apply that put the still off
/// wrote it (naming the picture), and as it is once it names `still`.
fn lock_screen_texts(t: &simurvan_theme::Theme, still: Option<&str>) -> (String, String) {
    use simurvan_theme::render::{Target, for_person_with_still};
    let reduced = reduced_motion();
    (
        for_person_with_still(t, Target::Hyprlock, reduced, None),
        for_person_with_still(t, Target::Hyprlock, reduced, still),
    )
}

/// Whether the lock screen's file is still exactly what an apply that put
/// `t`'s still off wrote, and simurvan's record says so: `t` is still the
/// theme worn, with the same choices. The caller holds the apply lock.
fn lock_screen_holds(t: &simurvan_theme::Theme, dirs: &theme_apply::Dirs) -> bool {
    let (written, _) = lock_screen_texts(t, None);
    theme_apply::holds(simurvan_theme::render::Target::Hyprlock, &written, dirs)
}

/// This person's lock screen still, `$XDG_STATE_HOME/simurvan/still.png`
/// (ADR 0357), when it is there and was made for `theme`
/// ([`theme_still::usable_for`]; review on #416).
fn lock_still_path(theme: &str) -> Option<String> {
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    theme_apply::dirs(
        env("XDG_CONFIG_HOME"),
        env("XDG_DATA_HOME"),
        env("XDG_STATE_HOME"),
        env("HOME"),
    )
    .and_then(|d| theme_still::usable_for(&d.state, theme))
    .map(|p| p.display().to_string())
}

/// Make the lock screen's still for `t` in `state` (ADR 0357).
fn make_still(t: &simurvan_theme::Theme, state: &Path) -> Result<theme_still::Made, String> {
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    let cache = theme_still::cache_dir(env("XDG_CACHE_HOME"), env("HOME"));
    theme_still::refresh(t, cache.as_deref(), state, &|p, b| {
        write_atomic(p, b, false).map(|_| ())
    })
}

/// The theme `theme still` makes the still of: `theme`, else the one worn,
/// dressed in the Appearance choices. After an apply (`after_apply`) it is
/// the theme that apply wore, named or not: dressed as [`worn_as`] dresses
/// it (lifted where it does not read when there is no choice), so the
/// still and the lock screen's file are made from the same theme.
fn still_theme(theme: Option<&str>, after_apply: bool) -> Result<simurvan_theme::Theme, ExitCode> {
    let page = appearance_panel::configured();
    let name = match theme {
        Some(name) => name.to_owned(),
        None => worn_theme(page.as_ref().map(|(n, _)| n.as_str()), false)?,
    };
    let t = load_theme(&name)?;
    let choice = page.as_ref().map(|(_, c)| c);
    Ok(match choice {
        _ if after_apply => dressed(t, choice),
        Some(c) if theme.is_none() => appearance_panel::dress(t, c),
        _ => t,
    })
}

/// `simurvan theme still` (ADR 0357): the worn theme's still frame for the
/// lock screen, made again only when what it is made from changed; prints
/// its path. The lock asks before each lock, bounded, so a frame the shell
/// drew since the theme was applied is the one shown.
///
/// The still is decoded holding no lock, then written under the apply lock
/// (Greptile on #486): a theme switch meanwhile never waits for a picture
/// to decode, and a still made for a theme no longer worn by then is not
/// written, so the lock screen never shows the theme worn before.
fn theme_still_cmd(theme: Option<&str>, quiet: bool, after_apply: bool) -> ExitCode {
    let t = match still_theme(theme, after_apply) {
        Ok(t) => t,
        Err(code) => return code,
    };
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    let Some(dirs) = theme_apply::dirs(
        env("XDG_CONFIG_HOME"),
        env("XDG_DATA_HOME"),
        env("XDG_STATE_HOME"),
        env("HOME"),
    ) else {
        eprintln!("error: cannot find the state location; set $HOME");
        return ExitCode::from(EXIT_IO);
    };
    let cache = theme_still::cache_dir(env("XDG_CACHE_HOME"), env("HOME"));
    // Asked before each lock: a still already made is only looked at.
    let ready = if let Some(made) = theme_still::kept(&t, cache.as_deref(), &dirs.state) {
        if !after_apply {
            return still_made(&made, quiet);
        }
        None
    } else {
        match theme_still::prepare(&t, cache.as_deref()) {
            Ok(r) => Some(r),
            Err(why) => {
                eprintln!("error: {why}");
                return ExitCode::from(EXIT_IO);
            }
        }
    };
    let _held = match hold_theme_apply() {
        Ok(held) => held,
        Err(code) => return code,
    };
    // Whether `t` is still the theme worn: after an apply, the lock
    // screen's file is still what that apply wrote for it (Greptile on
    // #486: `theme apply --theme X` wears X, not the saved choice);
    // before a lock, the worn theme still makes the same still.
    let current = if after_apply {
        lock_screen_holds(&t, &dirs)
    } else {
        theme.is_some()
            || still_theme(None, false)
                .is_ok_and(|now| theme_still::same_still(&now, &t, cache.as_deref()))
    };
    if !current {
        // Another theme was worn while this one's still was made: its
        // apply made its own.
        if !quiet {
            eprintln!("{}: no longer worn; its still was not written", t.name);
        }
        return ExitCode::SUCCESS;
    }
    let write = |p: &Path, b: &[u8]| write_atomic(p, b, false).map(|_| ());
    let made = match &ready {
        Some(r) => theme_still::publish(&t, cache.as_deref(), &dirs.state, r, &write),
        None => theme_still::refresh(&t, cache.as_deref(), &dirs.state, &write).map(Some),
    };
    match made {
        Ok(Some(made)) => {
            if after_apply {
                lock_screen_names_still(&t, &dirs);
            }
            still_made(&made, quiet)
        }
        // What the still was made from changed while it was made (Greptile
        // on #486): it is not written and the lock screen keeps naming the
        // picture, so the still a newer apply makes from the new picture is
        // the one named.
        Ok(None) => {
            if !quiet {
                eprintln!("{}: changed while its still was made; not written", t.name);
            }
            ExitCode::SUCCESS
        }
        Err(why) => {
            eprintln!("error: {why}");
            ExitCode::from(EXIT_IO)
        }
    }
}

/// `theme still`'s answer: the still's path, unless `quiet`.
fn still_made(made: &theme_still::Made, quiet: bool) -> ExitCode {
    if quiet {
        return ExitCode::SUCCESS;
    }
    match emit(&format!("{}\n", made.path.display())) {
        Ok(()) => ExitCode::SUCCESS,
        Err(code) => code,
    }
}

fn theme_apply_cmd(theme: Option<&str>, force: bool) -> ExitCode {
    // A theme that cannot be worn writes nothing, not even the lock
    // (audit RX-CL-5): `load_theme` says why below.
    let wearable = theme.is_none_or(|n| matches!(simurvan_theme::resolve(n), Some(Ok(_))));
    let _held = if wearable {
        match hold_theme_apply() {
            Ok(f) => Some(f),
            Err(code) => return code,
        }
    } else {
        None
    };
    // The Appearance page's choice (ADR 0195) dresses any theme; with no
    // theme given, the page's theme wins over system.toml's once it is used.
    // Read under the lock, so the newest choice is the one applied.
    let page = appearance_panel::configured();
    let name = match theme {
        Some(name) => name.to_owned(),
        None => match worn_theme(page.as_ref().map(|(n, _)| n.as_str()), true) {
            Ok(name) => name,
            Err(code) => return code,
        },
    };
    theme_apply_named(&name, page.as_ref().map(|(_, c)| c), force)
}

/// The theme worn for the Appearance page's `wanted` one (ADR 0354), the
/// one choice every path makes (`theme apply`, Appearance changes, By
/// hour, `theme remove`): the page's theme when it can be worn; else
/// system.toml's, the page's other choices still kept and worn; with no
/// page, system.toml's. `say` tells why the page's theme was passed over.
fn worn_theme(wanted: Option<&str>, say: bool) -> Result<String, ExitCode> {
    match wanted {
        Some(name) if matches!(resolve(name), Some(Ok(_))) => Ok(name.to_owned()),
        Some(name) => {
            if say {
                eprintln!(
                    "warning: your Appearance theme {name} cannot be worn now (simurvan theme check {name}); system.toml's theme is, your other choices are kept"
                );
            }
            configured_theme()
        }
        None => configured_theme(),
    }
}

/// Apply an Appearance choice whose theme for now is `wanted`, on the
/// theme [`worn_theme`] chooses. The caller holds the lock
/// ([`with_theme_lock`]) from before it read the choice.
fn apply_choice(wanted: &str, choice: &appearance_panel::Choice) -> ExitCode {
    match worn_theme(Some(wanted), true) {
        Ok(name) => theme_apply_named(&name, Some(choice), false),
        Err(code) => code,
    }
}

/// Hold the theme apply lock (ADR 0380, audit TH-3) until the file is
/// dropped: every apply holds it for all it writes, so two never mix
/// their files or their record.
fn hold_theme_apply() -> Result<std::fs::File, ExitCode> {
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    let Some(dirs) = theme_apply::dirs(
        env("XDG_CONFIG_HOME"),
        env("XDG_DATA_HOME"),
        env("XDG_STATE_HOME"),
        env("HOME"),
    ) else {
        eprintln!("error: cannot find the config and state locations; set $HOME");
        return Err(ExitCode::from(EXIT_IO));
    };
    theme_apply::hold(&dirs.state, theme_apply::LOCK_WAIT).map_err(|e| {
        eprintln!("error: the theme was not applied: {e}");
        ExitCode::from(EXIT_IO)
    })
}

/// `f`, holding the theme apply lock (ADR 0380) from before it reads or
/// keeps the Appearance choice until its apply is done: a change that
/// cannot hold it changes nothing, and one that waited reads the choice
/// the apply before it kept, so the newest request wins.
fn with_theme_lock(f: impl FnOnce() -> ExitCode) -> ExitCode {
    let _held = match hold_theme_apply() {
        Ok(held) => held,
        Err(code) => return code,
    };
    f()
}

/// `t` as it is worn: dressed with `choice` and settled after it
/// (ADR 0378), what still does not read said, never hidden; without a
/// choice, lifted where it does not read (ADR 0399).
fn worn_as(
    t: simurvan_theme::Theme,
    choice: Option<&appearance_panel::Choice>,
) -> simurvan_theme::Theme {
    let t = dressed(t, choice);
    if choice.is_some() {
        for i in t.check() {
            eprintln!("warning: with your Appearance choices, {}", i.message);
        }
    }
    t
}

/// `t` dressed as [`worn_as`] wears it, saying nothing: what the lock
/// screen's still is made from after an apply, so it is the theme the
/// apply wrote.
fn dressed(
    t: simurvan_theme::Theme,
    choice: Option<&appearance_panel::Choice>,
) -> simurvan_theme::Theme {
    if let Some(c) = choice {
        appearance_panel::dress(t, c)
    } else {
        let mut t = t;
        t.lift_unreadable();
        t
    }
}

/// Apply `name`, dressed with `choice`. The caller holds the lock
/// ([`hold_theme_apply`]).
fn theme_apply_named(
    name: &str,
    choice: Option<&appearance_panel::Choice>,
    force: bool,
) -> ExitCode {
    let name = name.to_owned();
    let t = match load_theme(&name) {
        Ok(t) => worn_as(t, choice),
        Err(code) => return code,
    };
    let reduced = reduced_motion();
    let env = |k| std::env::var_os(k).map(PathBuf::from);
    let Some(dirs) = theme_apply::dirs(
        env("XDG_CONFIG_HOME"),
        env("XDG_DATA_HOME"),
        env("XDG_STATE_HOME"),
        env("HOME"),
    ) else {
        eprintln!("error: cannot find the config and state locations; set $HOME");
        return ExitCode::from(EXIT_IO);
    };
    let (texts, still_after) = person_texts(&t, &dirs.state, reduced);
    let report = theme_apply::apply(
        &texts,
        &dirs.config,
        &dirs.data,
        &dirs.state.join(theme_apply::RECORD),
        force,
        &write_atomic,
    );
    for (path, outcome) in &report.files {
        match outcome {
            theme_apply::Outcome::Written => say!("wrote {} ({name})", path.display()),
            theme_apply::Outcome::WrittenKept(kept) => say!(
                "wrote {} ({name}); its changed copy is kept as {}",
                path.display(),
                kept.display()
            ),
            theme_apply::Outcome::Unchanged
            | theme_apply::Outcome::Recorded
            | theme_apply::Outcome::Theirs => {}
        }
    }
    match &report.lock {
        Some((path, theme_apply::LockConf::Placed)) => say!(
            "wrote {}: your lock screen, yours to change; the theme reaches it through simurvan-hyprlock-theme.conf",
            path.display()
        ),
        Some((path, theme_apply::LockConf::Replaced)) => say!(
            "wrote {}: the lock screen is yours to change from now on (it was simurvan's whole file); the theme reaches it through simurvan-hyprlock-theme.conf",
            path.display()
        ),
        Some((path, theme_apply::LockConf::Renewed)) => say!(
            "wrote {}: the new lock screen, in place of the earlier one you had not changed",
            path.display()
        ),
        Some((path, theme_apply::LockConf::LeftChanged)) => say!(
            "kept {} as you changed it; it no longer follows the theme. To follow it, make `source = simurvan-hyprlock-theme.conf` its first line and use the $simurvan_* colours, as {} does",
            path.display(),
            "/usr/share/simurvan/skel/hypr/hyprlock.conf"
        ),
        None => {}
    }
    say_placed(&report);
    apps_follow(&t, &dirs, &report, &name);
    // ADR 0358: the login screen wears this accent from the next start.
    publish_greeter_accent(t.colors.accent);
    // ADR 0380 (audit TH-7): the running Hyprland takes the new border
    // and rounding now, whether or not its watcher sees the file.
    if written(&dirs, &report, simurvan_theme::render::Target::Hyprland) {
        hyprland_reload();
    }
    // ADR 0235: the Neovim already running draws the new colours.
    let nvim_written = written(&dirs, &report, simurvan_theme::render::Target::Nvim);
    if nvim_written
        && let Some(run) = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from)
        && run.is_absolute()
    {
        let (done, failed) = nvim_live::recolour(&run, nvim_live::ANSWER_WITHIN);
        if done > 0 {
            say!("recoloured {done} running Neovim ({name})");
        }
        for (sock, why) in failed {
            tell!(
                "warning: the Neovim at {} was not recoloured: {why}",
                sock.display()
            );
        }
    }
    for (path, e) in &report.errors {
        eprintln!("error: could not write {}: {e}", path.display());
    }
    if still_after {
        still_later(&name);
    }
    if report.errors.is_empty() {
        ExitCode::SUCCESS
    } else {
        ExitCode::from(EXIT_IO)
    }
}

/// Ask the running Hyprland to read its config again (ADR 0380), the
/// theme's file then the person's `user.lua`, in the order a start reads
/// them, so the person's own settings still win over the theme's. Not
/// tried without a Hyprland (a TTY, a test, before the desktop starts),
/// nor while an update holds it paused or replaced its binary: the
/// update's own reload, or the restart, reads the new file. A Hyprland
/// that does not answer is not an error: the file is written.
fn hyprland_reload() {
    use simurvan_system::Exec as _;
    let run = std::env::var_os("XDG_RUNTIME_DIR");
    let sig = std::env::var_os("HYPRLAND_INSTANCE_SIGNATURE").filter(|s| !s.is_empty());
    if sig.is_none()
        || system_panel::desktop_marked(run.as_deref(), sig.as_deref(), "simurvan-paused")
        || system_panel::desktop_replaced(run.as_deref(), sig.as_deref())
    {
        return;
    }
    // A screen change being tried lives only in the running Hyprland: it
    // is put back on top of what the reload reads (review on #464).
    monitor_panel::reload_keeping_trial(|| {
        simurvan_system::Bounded(machine::HYPRCTL_LIMIT)
            .output("hyprctl", &["reload"])
            .is_ok()
    });
}

/// `simurvan theme greeter-accent` (ADR 0358): the record for `accent`,
/// strictly `#RRGGBB`, written whole into `dir`.
fn greeter_accent_write(accent: &str, dir: &Path) -> ExitCode {
    let Some(rgb) = simurvan_theme::greeter_accent::parse_arg(accent) else {
        eprintln!("error: the accent must be #RRGGBB");
        return ExitCode::from(EXIT_USAGE);
    };
    match simurvan_theme::greeter_accent::write(dir, rgb) {
        Ok(r) if r.fallback => {
            say!(
                "the login screen keeps saffron: {rgb} is under 3:1 on its night ({})",
                dir.display()
            );
            ExitCode::SUCCESS
        }
        Ok(r) => {
            say!("the login screen wears {} ({})", r.accent, dir.display());
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: could not write the login screen's accent: {e}");
            ExitCode::from(EXIT_IO)
        }
    }
}

/// Where the login screen's accent is published from (ADR 0358): the
/// record's directory, pkexec and the helper, each overridable for tests.
struct GreeterPublish {
    dir: PathBuf,
    pkexec: PathBuf,
    helper: PathBuf,
}

impl GreeterPublish {
    fn from_env() -> Self {
        let var =
            |k: &str, d: &str| std::env::var_os(k).map_or_else(|| PathBuf::from(d), PathBuf::from);
        Self {
            dir: var(
                "SIMURVAN_GREETER_ACCENT_DIR",
                simurvan_theme::greeter_accent::DIR,
            ),
            pkexec: var("SIMURVAN_PKEXEC", "/usr/bin/pkexec"),
            helper: var(
                "SIMURVAN_GREETER_ACCENT_HELPER",
                "/usr/share/simurvan/bin/greeter-accent",
            ),
        }
    }
    /// Whether the record already says `accent`.
    fn says(&self, accent: simurvan_theme::Rgb) -> bool {
        use simurvan_theme::greeter_accent as ga;
        let want = ga::to_json(&ga::record(accent));
        std::fs::read(self.dir.join(ga::FILE)).ok().as_deref() == Some(want.as_bytes())
    }
}

/// The person's runtime directory for the publisher's wish and lock
/// (`$XDG_RUNTIME_DIR/simurvan`), private to them.
fn greeter_publish_run() -> Option<PathBuf> {
    let run = std::env::var_os("XDG_RUNTIME_DIR").map(PathBuf::from)?;
    run.is_absolute().then(|| run.join("simurvan"))
}

/// The accent last asked for, as `theme apply` wrote it.
const GREETER_WISH: &str = "greeter-accent.wish";
/// Held by the one publisher at a time.
const GREETER_LOCK: &str = "greeter-accent.lock";
/// How long a login's publisher waits for the desktop's cover to go, so
/// the cover drawn wears the login screen's tint (ADR 0074, 0358).
const HANDOFF_WAIT: std::time::Duration = std::time::Duration::from_secs(15);
/// How long one helper may take (polkit answers the active session at once).
const HELPER_WAIT: std::time::Duration = std::time::Duration::from_secs(10);

/// ADR 0358: the login screen wears `accent` from its next start. The wish
/// is written to the person's runtime directory and one detached publisher
/// (`theme greeter-accent-publish`) is started: nothing here waits, so a
/// theme change or a login is never held by it. Only where pkexec and the
/// helper are installed. When the record already says `accent`, no
/// publisher starts; one still running re-reads the wish after each helper,
/// so the last choice always wins. polkit lets only the active local
/// session run the helper; anywhere else it is refused and nothing
/// changes. The last person who applied a theme or logged in wins.
fn publish_greeter_accent(accent: simurvan_theme::Rgb) {
    let p = GreeterPublish::from_env();
    if !p.pkexec.is_file() || !p.helper.is_file() {
        return;
    }
    let Some(run) = greeter_publish_run() else {
        return;
    };
    let wrote = std::fs::create_dir_all(&run).and_then(|()| {
        write_atomic(
            &run.join(GREETER_WISH),
            format!("{accent}\n").as_bytes(),
            false,
        )
        .map(|_| ())
    });
    if let Err(e) = wrote {
        tell!("warning: the login screen's accent was not passed on: {e}");
        return;
    }
    if p.says(accent) {
        return;
    }
    let me = std::env::current_exe().unwrap_or_else(|_| PathBuf::from("simurvan"));
    let spawned = std::process::Command::new(me)
        .args(["theme", "greeter-accent-publish"])
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
    if let Err(e) = spawned {
        tell!("warning: the login screen's accent was not passed on: {e}");
    }
}

/// `simurvan theme greeter-accent-publish` (ADR 0358): one at a time (a
/// lock in the runtime directory), after the desktop's cover has gone at a
/// login (`simurvan-handoff-done`, at most [`HANDOFF_WAIT`]), asks the
/// helper for the accent last wished, again while the wish changed under
/// it, and stops at the first refusal. Never says anything: it runs
/// detached.
fn greeter_accent_publisher() {
    let p = GreeterPublish::from_env();
    let Some(run) = greeter_publish_run() else {
        return;
    };
    let Ok(lock) = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(run.join(GREETER_LOCK))
    else {
        return;
    };
    if lock.lock().is_err() {
        return;
    }
    if let Some(parent) = run.parent() {
        let done = parent.join("simurvan-handoff-done");
        let end = std::time::Instant::now() + HANDOFF_WAIT;
        while !done.exists() && std::time::Instant::now() < end {
            std::thread::sleep(std::time::Duration::from_millis(200));
        }
    }
    // Each helper published the wish read before it; a wish that changed
    // meanwhile is published next. Bounded: a person cannot choose faster
    // than this settles.
    for _ in 0..8 {
        let wish = std::fs::read_to_string(run.join(GREETER_WISH)).unwrap_or_default();
        let Some(accent) = simurvan_theme::greeter_accent::parse_arg(wish.trim_end_matches('\n'))
        else {
            return;
        };
        if p.says(accent) || !greeter_helper(&p, accent) {
            return;
        }
    }
}

/// Runs the helper for `accent` through pkexec, at most [`HELPER_WAIT`]:
/// whether it succeeded.
fn greeter_helper(p: &GreeterPublish, accent: simurvan_theme::Rgb) -> bool {
    let Ok(mut child) = std::process::Command::new(&p.pkexec)
        .arg("--disable-internal-agent")
        .arg(&p.helper)
        .arg(accent.to_string())
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
    else {
        return false;
    };
    let end = std::time::Instant::now() + HELPER_WAIT;
    loop {
        match child.try_wait() {
            Ok(Some(status)) => return status.success(),
            Ok(None) if std::time::Instant::now() < end => {
                std::thread::sleep(std::time::Duration::from_millis(50));
            }
            _ => {
                let _ = child.kill();
                let _ = child.wait();
                return false;
            }
        }
    }
}

/// What became of the apps' own configs (ADR 0237), said.
fn say_placed(report: &theme_apply::Report) {
    for (path, t) in &report.theirs {
        say!(
            "kept {} as you have it: {} reads only that file, so it does not follow the theme. To follow it, move yours aside; the theme's is written there at the next login",
            path.display(),
            t.name()
        );
    }
    for (path, done, p) in &report.placed {
        match done {
            theme_apply::PlacedConf::Placed => match p.target {
                Some(t) => say!(
                    "wrote {}: yours to change; it takes in the theme's {}",
                    path.display(),
                    theme_apply::user_file(t).1
                ),
                None => say!(
                    "wrote {}: yours to change; {} follows the theme's dark or light",
                    path.display(),
                    p.app
                ),
            },
            theme_apply::PlacedConf::LeftOwn => say!(
                "kept {} as you have it; it does not follow the theme. To follow it, add {}",
                path.display(),
                p.line.replace('\n', " and ")
            ),
        }
    }
}

/// What [`theme_apply::apply`] did with `t`'s file.
fn outcome<'a>(
    dirs: &theme_apply::Dirs,
    report: &'a theme_apply::Report,
    t: simurvan_theme::render::Target,
) -> Option<&'a theme_apply::Outcome> {
    let file = theme_apply::user_path(t, &dirs.config, &dirs.data);
    report
        .files
        .iter()
        .find(|(p, _)| *p == file)
        .map(|(_, o)| o)
}

/// Whether [`theme_apply::apply`] wrote `t`'s file.
fn written(
    dirs: &theme_apply::Dirs,
    report: &theme_apply::Report,
    t: simurvan_theme::render::Target,
) -> bool {
    matches!(
        outcome(dirs, report, t),
        Some(theme_apply::Outcome::Written | theme_apply::Outcome::WrittenKept(_))
    )
}

/// ADR 0237: the running apps that can be told follow the theme
/// ([`apps_live`]). `GSettings` only for the account's own home and when a
/// GTK file was written or newly recorded; btop when its theme was
/// written. What could not be done is a warning: the files are written.
fn apps_follow(
    t: &simurvan_theme::Theme,
    dirs: &theme_apply::Dirs,
    report: &theme_apply::Report,
    name: &str,
) {
    use simurvan_theme::render::Target;
    let written = |t| written(dirs, report, t);
    let gtk_changed = [Target::Gtk4, Target::Gtk3].into_iter().any(|g| {
        written(g)
            || matches!(
                outcome(dirs, report, g),
                Some(theme_apply::Outcome::Recorded)
            )
    });
    let euid = effective_uid();
    if gtk_changed
        && let Some(euid) = euid
        && apps_live::own_home(
            &[&dirs.config, &dirs.data],
            &std::fs::read_to_string("/etc/passwd").unwrap_or_default(),
            euid,
        )
    {
        let told = apps_live::gsettings(
            simurvan_theme::apps::color_scheme(t),
            simurvan_theme::apps::adw_gtk3(t),
            written(Target::Gtk3),
            &apps_live::run_gsettings(),
            &apps_live::finish_gsettings,
        );
        if !told.said.is_empty() {
            say!("GSettings: {} ({name})", told.said.join(", "));
        }
        for w in told.warnings {
            tell!("warning: GSettings: {w}");
        }
    }
    if written(Target::Btop)
        && let Some(euid) = euid
    {
        let pids = apps_live::btops(Path::new("/proc"), euid);
        match apps_live::tell_btops(&pids) {
            Ok(()) if !pids.is_empty() => {
                say!(
                    "told {} running btop to read the theme again ({name})",
                    pids.len()
                );
            }
            Ok(()) => {}
            Err(why) => tell!("warning: btop was not told to read the theme again: {why}"),
        }
    }
}

/// Writes a command's output to stdout. A reader that went away
/// (`simurvan theme render foot | head -1`, a shell that restarted) is not
/// an error: Rust ignores SIGPIPE, so `print!` would panic with exit 101
/// instead. Any other write failure (a full disk behind a redirect) is
/// said, and answered with the I/O exit code.
///
/// # Errors
///
/// The exit code to return after a failed write.
pub(crate) fn emit(text: &str) -> Result<(), ExitCode> {
    write_stdout(text).map_err(|e| {
        eprintln!("error: could not write the output: {e}");
        ExitCode::from(EXIT_IO)
    })
}

/// Writes a line of a command's report on what it did or is doing (an
/// update, a rollback, a boot step, a file kept) to stdout; [`say!`] takes
/// it as `println!` does. The work decides the exit, never the line: a
/// reader that went away is not said, any other write failure is said once
/// on stderr as a warning, and the command goes on either way.
pub(crate) fn say(text: &str) {
    static WARNED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    if let Err(e) = write_stdout(text)
        && !WARNED.swap(true, std::sync::atomic::Ordering::Relaxed)
    {
        tell!("warning: could not write the output: {e}");
    }
}

/// Writes `text` to stderr; [`tell!`] takes it as `eprintln!` does. A
/// failed write is dropped: after a hangup the terminal answers EIO, a
/// reader that went away EPIPE, and `eprintln!` panics on both (audit
/// RX-SY-13, ADR 0154). The exit code still says how the command ended.
pub(crate) fn tell(text: &str) {
    let mut err = std::io::stderr().lock();
    let _ = err.write_all(text.as_bytes()).and_then(|()| err.flush());
}

/// [`emit`] when `text` is what the command gives, else [`say`].
///
/// # Errors
///
/// The exit code to return after a failed write of the product.
pub(crate) fn emit_or_say(product: bool, text: &str) -> Result<(), ExitCode> {
    if product {
        emit(text)
    } else {
        say(text);
        Ok(())
    }
}

/// `text` on stdout, flushed; a reader that went away (EPIPE: Rust ignores
/// SIGPIPE) is no error.
fn write_stdout(text: &str) -> std::io::Result<()> {
    let mut out = std::io::stdout().lock();
    match out.write_all(text.as_bytes()).and_then(|()| out.flush()) {
        Err(e) if e.kind() == std::io::ErrorKind::BrokenPipe => Ok(()),
        r => r,
    }
}

/// Each item on its own line, for [`emit`].
fn lines<T: std::fmt::Display>(items: impl IntoIterator<Item = T>) -> String {
    let mut text = String::new();
    for item in items {
        text.push_str(&item.to_string());
        text.push('\n');
    }
    text
}

fn with_path(
    file: Option<PathBuf>,
    default: fn() -> Option<PathBuf>,
    f: impl FnOnce(PathBuf) -> ExitCode,
) -> ExitCode {
    if let Some(p) = file.or_else(default) {
        f(p)
    } else {
        eprintln!("error: cannot find a config location; set $HOME or pass --file");
        ExitCode::from(EXIT_IO)
    }
}

fn doctor() -> ExitCode {
    use std::fmt::Write as _;
    let mut results = simurvan_doctor::run_all(&Host::system());
    // The person's own defaults (ADR 0259), read from their XDG files: not
    // as root, whose home is not theirs.
    if effective_uid().is_some_and(|u| u != 0) {
        results.push(defaults_check(&defaults::Env::from_process()));
    }
    let (summary, code) = match simurvan_doctor::overall(&results) {
        Status::Fail => ("Some checks failed.", ExitCode::from(EXIT_FAILED)),
        Status::Warn => ("Usable, with warnings.", ExitCode::SUCCESS),
        Status::Pass => ("All checks passed.", ExitCode::SUCCESS),
    };
    // A reader that stops early (`simurvan doctor | grep -q …`, `| head`)
    // closes the pipe: still answer with the checks' status instead of
    // panicking on the broken pipe (exit 101). Any other failed write (a
    // full disk behind a redirect) is exit 3 (audit RX-CL-6).
    let mut text = String::new();
    for r in &results {
        let _ = writeln!(text, "{r}");
    }
    let _ = writeln!(text, "\n{summary}");
    emit(&text).map_or_else(|c| c, |()| code)
}

/// The health check's line on the default apps (ADR 0259): a kind a key
/// opens with no app installed for it warns (its key would only say so);
/// the web browser only notes it, since Chromium comes with the first
/// boot online; the other kinds are a note.
fn defaults_check(env: &defaults::Env) -> simurvan_doctor::CheckResult {
    let (keyed, rest) = defaults::unopened(env);
    let (later, now): (Vec<&str>, Vec<&str>) = keyed.iter().partition(|k| **k == "Web browser");
    let mut notes = Vec::new();
    if !later.is_empty() {
        notes.push("no web browser yet (Chromium comes with the first boot online)".to_owned());
    }
    if !rest.is_empty() {
        notes.push(format!(
            "nothing opens yet: {}",
            rest.join(", ").to_lowercase()
        ));
    }
    let hint = "Choose or install one in the menu: Settings, Default apps";
    simurvan_doctor::CheckResult {
        id: "defaults",
        status: if now.is_empty() {
            Status::Pass
        } else {
            Status::Warn
        },
        summary: if now.is_empty() {
            "every key's app is installed".to_owned()
        } else {
            format!("no app for: {}", now.join(", ").to_lowercase())
        },
        details: notes,
        hint: if now.is_empty() {
            String::new()
        } else {
            hint.to_owned()
        },
    }
}

/// Under `sudo` (`owner`, [`simurvan_config::caller_owner`]) root reads
/// the person's file as theirs: through `load_owned`, which follows only
/// their own links, never waits on a FIFO, and says what is wrong in one
/// line that quotes nothing of the file (ADR 0096, audit RX-CL-1).
fn config_check(path: &Path, owner: Option<u32>) -> ExitCode {
    if let Some(uid) = owner {
        return match simurvan_config::load_owned(path, uid) {
            Ok(Some(loaded)) => checked_ok(path, &loaded),
            Ok(None) => {
                eprintln!(
                    "error: could not read {}: it does not exist",
                    path.display()
                );
                ExitCode::from(EXIT_IO)
            }
            Err(e) => refused(&e),
        };
    }
    match simurvan_config::load(path) {
        Ok(loaded) => checked_ok(path, &loaded),
        Err(ConfigError::Invalid { diagnostics, .. }) => {
            let text = lines(&diagnostics);
            if let Err(code) = emit(&text) {
                return code;
            }
            let n = diagnostics
                .iter()
                .filter(|d| d.severity == Severity::Error)
                .count();
            eprintln!("{}: {n} error(s)", path.display());
            ExitCode::from(EXIT_FAILED)
        }
        Err(e @ ConfigError::Parse { .. }) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_FAILED)
        }
        Err(e @ ConfigError::Io { .. }) => {
            eprintln!("error: {e}");
            ExitCode::from(EXIT_IO)
        }
    }
}

/// `config get`: one key of system.toml as a script reads it (ADR 0135):
/// a string as it is, a number or `true`/`false`, a list or a table as
/// JSON, an unset key (`system.timezone`) as an empty line. No file is the defaults; a
/// file that is not valid gives no value (exit 1), so a caller never acts
/// on half a file.
fn config_get(path: &Path, key: &str, owner: Option<u32>) -> ExitCode {
    let config = match owner {
        Some(uid) => match simurvan_config::load_owned(path, uid) {
            Ok(Some(loaded)) => Ok(loaded.config),
            Ok(None) => defaults(),
            Err(e) => Err(refused(&e)),
        },
        None => own_config(path),
    };
    match config {
        Ok(c) => config_value(&c, key),
        Err(code) => code,
    }
}

/// `config get`'s file, read with the caller's own rights.
fn own_config(path: &Path) -> Result<simurvan_config::SystemConfig, ExitCode> {
    match std::fs::read_to_string(path) {
        Ok(text) => match simurvan_config::load_str(&text, path) {
            Ok(loaded) => Ok(loaded.config),
            Err(ConfigError::Invalid { diagnostics, .. }) => {
                for d in diagnostics.iter().filter(|d| d.severity == Severity::Error) {
                    eprintln!("{}: {d}", path.display());
                }
                Err(ExitCode::from(EXIT_FAILED))
            }
            Err(e) => {
                eprintln!("error: {e}");
                Err(ExitCode::from(EXIT_FAILED))
            }
        },
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => defaults(),
        Err(e) => {
            eprintln!("error: cannot read {}: {e}", path.display());
            Err(ExitCode::from(EXIT_IO))
        }
    }
}

/// The settings with no file: every key at its default.
fn defaults() -> Result<simurvan_config::SystemConfig, ExitCode> {
    simurvan_config::SystemConfig::from_toml_str("schema_version = 1").map_err(|e| {
        eprintln!("error: {e}");
        ExitCode::from(EXIT_FAILED)
    })
}

/// One key of `config` as `config get` prints it.
fn config_value(config: &simurvan_config::SystemConfig, key: &str) -> ExitCode {
    let value = serde_json::to_value(config)
        .ok()
        .and_then(|v| key.split('.').try_fold(v, |v, part| v.get(part).cloned()));
    let text = match value {
        Some(serde_json::Value::String(s)) => s,
        Some(serde_json::Value::Null) => String::new(),
        Some(v) => v.to_string(),
        None => {
            eprintln!("error: `{key}` is not a key of system.toml (docs/CONFIG.md)");
            return ExitCode::from(EXIT_USAGE);
        }
    };
    emit(&format!("{text}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `config check`'s answer for a file that loaded: its warnings, then ok.
fn checked_ok(path: &Path, loaded: &simurvan_config::Loaded) -> ExitCode {
    let text = lines(
        loaded
            .warnings
            .iter()
            .map(ToString::to_string)
            .chain([format!("{}: ok", path.display())]),
    );
    emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// A person's file root would not read for them (ADR 0096): one line, no
/// text of the file, and where to see the details.
fn refused(e: &simurvan_config::Refused) -> ExitCode {
    eprintln!("error: {e}");
    eprintln!("       run `simurvan config check` without sudo to see what is wrong");
    ExitCode::from(EXIT_FAILED)
}

/// `simurvan hardware ...` (ADR 0042).
fn hardware(c: HardwareCmd) -> ExitCode {
    match c {
        HardwareCmd::Plan { json, root } => hardware_plan(&root, json),
        HardwareCmd::Check { apply, root } => hardware_check(&root, apply),
        HardwareCmd::Modules { root } => hardware_modules(&root),
    }
}

/// `simurvan firmware ...` (ADR 0221).
fn firmware(c: FirmwareCmd) -> ExitCode {
    match c {
        FirmwareCmd::Status => firmware_panel::status(),
        FirmwareCmd::Devices => firmware_panel::devices(),
        FirmwareCmd::Consent { answer } => {
            firmware_panel::consent(answer.as_deref().map(|a| a == "on"))
        }
        FirmwareCmd::Refresh => firmware_panel::refresh(),
        FirmwareCmd::Update { device, yes } => firmware_panel::update(&device, yes),
    }
}

/// `simurvan restart ...` (ADR 0338): the System panel's own restarts.
fn restart(c: RestartCmd) -> ExitCode {
    use system_panel::Action;
    system_panel::act(&match c {
        RestartCmd::Shell => Action::ShellRestart,
        RestartCmd::Wifi => Action::WifiRestart,
        RestartCmd::Bluetooth => Action::BluetoothRestart,
        RestartCmd::Sound => Action::SoundRestart,
    })
}

fn system(c: SystemCmd) -> ExitCode {
    use system_panel::Action;
    let action = match c {
        SystemCmd::About => return system_panel::about(),
        SystemCmd::Time => return system_panel::time(),
        SystemCmd::Online => return system_panel::online_cmd(),
        SystemCmd::TimeSync => Action::TimeSync,
        SystemCmd::Timezone { zone } => Action::Timezone(zone),
        SystemCmd::WifiRestart => Action::WifiRestart,
        SystemCmd::BluetoothRestart => Action::BluetoothRestart,
        SystemCmd::SoundRestart => Action::SoundRestart,
        SystemCmd::ShellRestart => Action::ShellRestart,
        SystemCmd::Password => Action::Password,
        SystemCmd::Doctor => Action::Doctor,
        SystemCmd::FirmwareSetup => Action::FirmwareSetup,
    };
    system_panel::act(&action)
}

fn pointer(c: PointerCmd) -> ExitCode {
    match c {
        PointerCmd::Get => pointer_panel::get(),
        PointerCmd::Set {
            natural_scroll,
            tap_to_click,
            disable_while_typing,
            mouse_natural_scroll,
            speed,
            touchpad,
        } => pointer_panel::set(pointer_panel::Change {
            natural_scroll,
            tap_to_click,
            disable_while_typing,
            mouse_natural_scroll,
            speed,
            touchpad_enabled: touchpad,
        }),
    }
}

fn parse_variant(s: &str) -> Result<(String, String), String> {
    s.split_once(':')
        .map(|(l, v)| (l.to_string(), v.to_string()))
        .filter(|(l, v)| !l.is_empty() && !v.is_empty())
        .ok_or_else(|| format!("{s}: expected LAYOUT:VARIANT"))
}

fn menu(c: MenuCmd) -> ExitCode {
    let MenuCmd::Keys {
        out,
        data_dirs,
        xkb,
        variants,
    } = c;
    let dirs = if data_dirs.is_empty() {
        menu_keys::data_dirs()
    } else {
        data_dirs
    };
    let text = menu_keys::build(
        &menu_keys::all_apps(&dirs),
        &menu_keys::layout_keys(&xkb, &variants),
    );
    let Some(path) = out.or_else(menu_keys::default_out) else {
        eprintln!("simurvan menu keys: no HOME and no --out");
        return ExitCode::from(EXIT_IO);
    };
    if path.as_os_str() == "-" {
        return emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS);
    }
    // Written whole or not at all (the menu reads it while it is written).
    match write_text(&path, &text) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("simurvan menu keys: {}: {e}", path.display());
            ExitCode::from(EXIT_IO)
        }
    }
}

fn keyboard(c: KeyboardCmd) -> ExitCode {
    match c {
        KeyboardCmd::List => keyboard_panel::list(),
        KeyboardCmd::Get => keyboard_panel::get(),
        KeyboardCmd::Next => keyboard_panel::next(),
        KeyboardCmd::Set {
            layouts,
            switch,
            repeat_rate,
            repeat_delay,
        } => keyboard_panel::set(&layouts, switch.as_deref(), repeat_rate, repeat_delay),
    }
}

fn project(c: ProjectCmd) -> ExitCode {
    match c {
        ProjectCmd::List { file } => shell_cmds::project_list(file),
        ProjectCmd::Add { name, path, file } => {
            with_path(file, simurvan_config::default_path, |p| {
                project_add(&p, &name, &path)
            })
        }
        ProjectCmd::Suggest { home, file } => project_panel::suggest_cmd(home, file),
        ProjectCmd::Folder { path, file } => project_panel::folder_cmd(&path, file),
    }
}

/// TOML's basic string for `s`: quotes, backslashes and control characters
/// escaped.
fn toml_string(s: &str) -> String {
    use std::fmt::Write as _;
    let mut out = String::with_capacity(s.len() + 2);
    out.push('"');
    for c in s.chars() {
        match c {
            '"' => out.push_str("\\\""),
            '\\' => out.push_str("\\\\"),
            c if c.is_control() => {
                let _ = write!(out, "\\u{:04X}", u32::from(c));
            }
            c => out.push(c),
        }
    }
    out.push('"');
    out
}

/// The text of `config` with a project `name` at `folder` added at its end,
/// checked as the whole file: a name taken or not valid, or a file that is
/// not valid already, is refused with the reason.
fn with_project(config: &str, name: &str, folder: &Path, at: &Path) -> Result<String, String> {
    use std::fmt::Write as _;
    let folder = folder.to_str().ok_or("the folder's name is not UTF-8")?;
    let mut text = if config.trim().is_empty() {
        "schema_version = 1\n".to_owned()
    } else {
        config.to_owned()
    };
    if !text.ends_with('\n') {
        text.push('\n');
    }
    let _ = write!(
        text,
        "\n[[project]]\nname = {}\npath = {}\n",
        toml_string(name),
        toml_string(folder)
    );
    match simurvan_config::load_str(&text, at) {
        Ok(l) if l.config.projects.iter().any(|p| p.name == name) => Ok(text),
        Ok(_) => Err("the project could not be added".into()),
        Err(e) => Err(e.to_string()),
    }
}

fn project_add(path: &Path, name: &str, folder: &Path) -> ExitCode {
    if !folder.is_absolute() || !folder.is_dir() {
        eprintln!("error: {} is not a folder", folder.display());
        return ExitCode::from(EXIT_FAILED);
    }
    let config = match std::fs::read_to_string(path) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
        Err(e) => {
            eprintln!("error: could not read {}: {e}", path.display());
            return ExitCode::from(EXIT_IO);
        }
    };
    let text = match with_project(&config, name, folder, path) {
        Ok(t) => t,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    match write_atomic(path, text.as_bytes(), false) {
        Ok(_) => {
            say!("added project {name}");
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: could not write {}: {e}", path.display());
            ExitCode::from(EXIT_IO)
        }
    }
}

fn config_init(path: &Path, force: bool) -> ExitCode {
    if path.exists() && !force {
        eprintln!(
            "error: {} already exists; nothing changed (use --force to replace it, a backup is kept)",
            path.display()
        );
        return ExitCode::from(EXIT_FAILED);
    }
    match write_atomic(path, simurvan_config::EXAMPLE.as_bytes(), true) {
        Ok(backup) => {
            if let Some(b) = backup {
                say!("previous config saved to {}", b.display());
            }
            say!("wrote {}", path.display());
            ExitCode::SUCCESS
        }
        Err(e) => {
            eprintln!("error: could not write {}: {e}", path.display());
            ExitCode::from(EXIT_IO)
        }
    }
}

/// The file a path finally names, following symlinks one link at a time
/// (a dangling one too, so its target is created). A dotfile manager's
/// link (stow, chezmoi) must stay a link: the new text goes to its target.
///
/// A link is followed only where [`may_follow`] allows it (ADR 0148): one
/// someone else planted in a directory others can write (`/tmp`, a shared
/// `--output` directory) is refused, so a write as root never lands in the
/// file it points at (audit RC-4).
fn follow_symlinks(path: &Path) -> std::io::Result<PathBuf> {
    follow_symlinks_as(path, effective_uid())
}

/// [`follow_symlinks`] for a process whose effective uid is `euid`.
fn follow_symlinks_as(path: &Path, euid: Option<u32>) -> std::io::Result<PathBuf> {
    use std::os::unix::fs::MetadataExt as _;
    // The kernel's own limit (MAXSYMLINKS).
    const MAX_LINKS: usize = 40;
    let mut p = path.to_path_buf();
    for _ in 0..MAX_LINKS {
        match std::fs::symlink_metadata(&p) {
            Ok(m) if m.file_type().is_symlink() => {
                let dir = p
                    .parent()
                    .filter(|d| !d.as_os_str().is_empty())
                    .unwrap_or(Path::new("."));
                let d = std::fs::metadata(dir)?;
                if !may_follow(m.uid(), d.mode(), d.uid(), euid) {
                    return Err(std::io::Error::new(
                        std::io::ErrorKind::PermissionDenied,
                        format!(
                            "{} is a symbolic link another account made in a directory others can write; not following it (ADR 0148)",
                            p.display()
                        ),
                    ));
                }
                let target = std::fs::read_link(&p)?;
                p = match p.parent() {
                    Some(dir) if target.is_relative() => dir.join(target),
                    _ => target,
                };
            }
            Ok(_) => return Ok(p),
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(p),
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::other(format!(
        "{}: more than {MAX_LINKS} symbolic links",
        path.display()
    )))
}

/// Whether a link owned by `link_uid`, in a directory of mode `dir_mode`
/// owned by `dir_uid`, may be followed by a process whose effective uid is
/// `euid` (ADR 0148). The kernel's `fs.protected_symlinks` rule, applied to every
/// directory others can write, sticky or not: there a link is followed
/// only when it belongs to the directory's owner or to the follower. In a
/// directory only its owner can write, every link is followed. `euid`
/// `None` (not known) leaves only the owner's links.
fn may_follow(link_uid: u32, dir_mode: u32, dir_uid: u32, euid: Option<u32>) -> bool {
    let shared = dir_mode & 0o022 != 0;
    !shared || link_uid == dir_uid || Some(link_uid) == euid
}

/// This process's effective uid, from the `Uid:` line of
/// `/proc/self/status` (proc(5): real, effective, saved, filesystem);
/// `None` when it cannot be read.
fn effective_uid() -> Option<u32> {
    let status = std::fs::read_to_string("/proc/self/status").ok()?;
    status
        .lines()
        .find_map(|l| l.strip_prefix("Uid:"))?
        .split_whitespace()
        .nth(1)?
        .parse()
        .ok()
}

/// Write `bytes` to `path` so that a crash at any point leaves either the old
/// file or the new one, never a partial file: write to a temp file in the same
/// directory, fsync it, then rename over the target. A symlinked `path` keeps
/// its link and its target is written. An existing target keeps its mode and,
/// when the writer may give it ([`owner_to_keep`]), its owner. With `backup`, an existing target is kept as `<name>.bak`, or as
/// `<name>.bak.1`, `.bak.2`… when that is taken: a backup is never replaced.
///
/// The temp file is made with `O_EXCL` (never through a link someone planted
/// at its name in a shared directory) and, over an existing file, readable by
/// its owner only until it takes the old file's mode (audit RC-4).
///
/// Once the rename is done the new file is in place: a failed sync of the
/// directory afterwards is a warning, not a failed write.
fn write_atomic(path: &Path, bytes: &[u8], backup: bool) -> std::io::Result<Option<PathBuf>> {
    use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _};
    let path = &follow_symlinks(path)?;
    let dir = path
        .parent()
        .filter(|d| !d.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    std::fs::create_dir_all(dir)?;

    let old = match std::fs::metadata(path) {
        Ok(m) => Some(m),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => return Err(e),
    };
    // The temp file first: a write that cannot start leaves no backup
    // behind it (audit RX-CL-14).
    let (tmp, mut f) = create_temp(dir, path, old.is_some())?;
    if let Ok(m) = f.metadata() {
        remove_stale_temps(dir, path, &tmp, m.uid());
    }
    let backup = match &old {
        Some(_) if backup => match keep_backup(path, dir) {
            Ok(b) => Some(b),
            Err(e) => {
                drop(f);
                let _ = std::fs::remove_file(&tmp);
                return Err(e);
            }
        },
        _ => None,
    };
    let result = (|| {
        f.write_all(bytes)?;
        if let Some(m) = &old {
            // The owner first: a chown clears the set-id bits.
            let now = f.metadata()?;
            let mut mode = m.mode() & 0o7777;
            match owner_to_keep((now.uid(), now.gid()), (m.uid(), m.gid())) {
                Keep::Same => {}
                Keep::Owner(uid, gid) => std::os::unix::fs::fchown(&f, Some(uid), Some(gid))?,
                Keep::Group(gid) => {
                    // Only a group the writer is in; otherwise the writer's.
                    let _ = std::os::unix::fs::fchown(&f, None, Some(gid));
                }
                Keep::Writers => {
                    tell!(
                        "warning: {} belonged to uid {}; the new file is yours",
                        path.display(),
                        m.uid()
                    );
                    // Another account's set-id bits are not the writer's to give.
                    mode &= 0o777;
                }
            }
            f.set_permissions(std::fs::Permissions::from_mode(mode))?;
        }
        f.sync_all()?;
        std::fs::rename(&tmp, path)
    })();
    if let Err(e) = result {
        let _ = std::fs::remove_file(&tmp);
        // The old file is still in place: a backup of it is not needed.
        if let Some(b) = &backup {
            let _ = std::fs::remove_file(b);
        }
        return Err(e);
    }
    // Persist the rename itself.
    if let Err(e) = std::fs::File::open(dir).and_then(|d| d.sync_all()) {
        eprintln!(
            "warning: wrote {}, but could not sync {}: {e}; a power cut now could bring the old file back",
            path.display(),
            dir.display()
        );
    }
    Ok(backup)
}

/// [`write_atomic`] for text, without a backup: the one way every panel
/// writes its file (audit TH-4).
pub(crate) fn write_text(path: &Path, text: &str) -> std::io::Result<()> {
    write_atomic(path, text.as_bytes(), false).map(|_| ())
}

/// Removes temp files an earlier write of `path` left behind when it was
/// stopped between making and renaming them, such as the session's
/// `timeout 2 simurvan theme apply` at a slow login (audit RX-CL-15):
/// regular files named `.<name>.tmp-…` other than `ours`, owned by `me`
/// (the owner of `ours`) and untouched for a minute, so a write running now
/// keeps its own. Best effort: what cannot be read or removed stays, and
/// the write goes on.
fn remove_stale_temps(dir: &Path, path: &Path, ours: &Path, me: u32) {
    use std::os::unix::fs::MetadataExt as _;
    let mut prefix = std::ffi::OsString::from(".");
    prefix.push(path.file_name().unwrap_or_default());
    prefix.push(".tmp-");
    let prefix = prefix.as_encoded_bytes();
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        if !entry.file_name().as_encoded_bytes().starts_with(prefix) || entry.path() == ours {
            continue;
        }
        let Ok(m) = std::fs::symlink_metadata(entry.path()) else {
            continue;
        };
        let old = m
            .modified()
            .ok()
            .and_then(|t| t.elapsed().ok())
            .is_some_and(|age| age >= std::time::Duration::from_secs(60));
        if m.file_type().is_file() && m.uid() == me && old {
            let _ = std::fs::remove_file(entry.path());
        }
    }
}

/// Whose the new file of [`write_atomic`] is, from the writer's (uid, gid)
/// as the temp file has them and the old file's.
#[derive(Debug, PartialEq, Eq)]
enum Keep {
    /// Already the old file's owner and group.
    Same,
    /// Root writes: the old file's owner and group.
    Owner(u32, u32),
    /// The writer owned the old file too: its group, when the writer may.
    Group(u32),
    /// Another account's file, written by someone else than root: the
    /// writer cannot give it away (EPERM), so the new file is the writer's
    /// (audit RX-CL-8: a file root once wrote in a person's home failed
    /// `theme apply` at every login).
    Writers,
}

fn owner_to_keep(writer: (u32, u32), old: (u32, u32)) -> Keep {
    if writer == old {
        Keep::Same
    } else if writer.0 == 0 {
        Keep::Owner(old.0, old.1)
    } else if writer.0 == old.0 {
        Keep::Group(old.1)
    } else {
        Keep::Writers
    }
}

/// A new temp file beside `path` (`.<name>.tmp-<pid>-<n>`), created with
/// `O_EXCL`: a name that exists, a planted link included, is skipped, never
/// opened. Over an existing file it starts as 0600; a new file gets 0666
/// less the umask, as `File::create` gives.
fn create_temp(
    dir: &Path,
    path: &Path,
    over_old: bool,
) -> std::io::Result<(PathBuf, std::fs::File)> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let pid = std::process::id();
    for n in 0..100_u32 {
        let mut name = std::ffi::OsString::from(".");
        name.push(path.file_name().unwrap_or_default());
        name.push(format!(".tmp-{pid}-{n}"));
        let tmp = dir.join(name);
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(if over_old { 0o600 } else { 0o666 })
            .open(&tmp)
        {
            Ok(f) => return Ok((tmp, f)),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::other(format!(
        "no free temp file name beside {}",
        path.display()
    )))
}

/// Keep the file at `path` as the first free one of `<name>.bak`,
/// `<name>.bak.1`, `<name>.bak.2`…, and return its path. A hard link: the
/// old file itself (its mode, owner and time), made at once, and a name that
/// exists is never replaced. Where links are refused (a FAT disk) it is
/// copied into a new file instead, still never over another.
fn keep_backup(path: &Path, dir: &Path) -> std::io::Result<PathBuf> {
    let name = path.file_name().unwrap_or_default();
    for n in 0..1000_u32 {
        let mut b = name.to_os_string();
        b.push(if n == 0 {
            ".bak".to_owned()
        } else {
            format!(".bak.{n}")
        });
        let b = dir.join(b);
        let made = match std::fs::hard_link(path, &b) {
            Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => copy_new(path, &b),
            r => r,
        };
        match made {
            Ok(()) => return Ok(b),
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => {}
            Err(e) => return Err(e),
        }
    }
    Err(std::io::Error::other(format!(
        "{}: 1000 backups exist already; remove some",
        path.display()
    )))
}

/// Copy `from` into `to`, which must not exist yet, with `from`'s mode.
fn copy_new(from: &Path, to: &Path) -> std::io::Result<()> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let mut src = std::fs::File::open(from)?;
    let mut dst = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(to)?;
    let result = (|| {
        std::io::copy(&mut src, &mut dst)?;
        dst.set_permissions(src.metadata()?.permissions())?;
        dst.sync_all()
    })();
    if result.is_err() {
        let _ = std::fs::remove_file(to);
    }
    result
}

#[cfg(test)]
mod write_atomic_tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::{Keep, owner_to_keep, write_atomic};
    use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _};

    #[test]
    fn a_link_planted_at_the_temp_name_is_not_followed() {
        // Someone who can write the directory (`/tmp`, `--output`) plants
        // the temp name before the write (audit RC-4).
        let d = tempfile::tempdir().unwrap();
        let victim = d.path().join("victim");
        std::fs::write(&victim, "secret\n").unwrap();
        let out = d.path().join("out.conf");
        // The name `create_temp` tries first (`.<name>.tmp-<pid>-0`).
        let planted = d
            .path()
            .join(format!(".out.conf.tmp-{}-0", std::process::id()));
        std::os::unix::fs::symlink(&victim, &planted).unwrap();

        let _ = write_atomic(&out, b"new\n", false);

        assert_eq!(std::fs::read_to_string(&victim).unwrap(), "secret\n");
        assert_eq!(std::fs::read_to_string(&out).unwrap(), "new\n");
        assert!(
            std::fs::symlink_metadata(&planted)
                .unwrap()
                .file_type()
                .is_symlink(),
            "the planted link was used"
        );
    }

    #[test]
    fn the_old_files_mode_is_kept() {
        // `chmod 600 system.toml`, then `config init --force` (audit RC-4).
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("system.toml");
        std::fs::write(&f, "mine\n").unwrap();
        std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o600)).unwrap();

        write_atomic(&f, b"new\n", true).unwrap();

        let mode = std::fs::metadata(&f).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode, 0o600, "mode {mode:o}");
    }

    #[test]
    fn a_new_file_gets_the_usual_mode() {
        // No old file: 0666 less the umask, as `File::create` gave.
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("new.conf");
        let plain = d.path().join("plain");
        std::fs::File::create(&plain).unwrap();

        write_atomic(&f, b"x\n", false).unwrap();

        let mode =
            |p: &std::path::Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode(&f), mode(&plain));
    }

    /// Audit RX-CL-14: when no temp file could be made (a full disk, every
    /// temp name taken) the write failed but a fresh backup stayed behind,
    /// and the next run's backup took a new name beside it.
    #[test]
    fn a_write_that_cannot_start_leaves_no_backup() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("system.toml");
        std::fs::write(&f, "old\n").unwrap();
        let pid = std::process::id();
        for n in 0..100 {
            std::fs::write(d.path().join(format!(".system.toml.tmp-{pid}-{n}")), "").unwrap();
        }

        assert!(write_atomic(&f, b"new\n", true).is_err());

        assert_eq!(std::fs::read_to_string(&f).unwrap(), "old\n");
        assert!(
            !d.path().join("system.toml.bak").exists(),
            "a backup was left behind"
        );
    }

    /// Audit RX-CL-15: a write stopped between making its temp file and
    /// renaming it left `.<name>.tmp-PID-N` behind, and nothing removed it.
    #[test]
    fn a_temp_file_left_by_a_stopped_write_is_removed() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("colors.conf");
        let stale = d.path().join(".colors.conf.tmp-999999-0");
        let fresh = d.path().join(".colors.conf.tmp-999999-1");
        let other = d.path().join(".other.conf.tmp-999999-0");
        for p in [&stale, &fresh, &other] {
            std::fs::write(p, "half\n").unwrap();
        }
        let hour_ago = std::time::SystemTime::now() - std::time::Duration::from_secs(3600);
        for p in [&stale, &other] {
            std::fs::File::options()
                .write(true)
                .open(p)
                .unwrap()
                .set_modified(hour_ago)
                .unwrap();
        }

        write_atomic(&f, b"new\n", false).unwrap();

        assert!(!stale.exists(), "the stale temp file stayed");
        assert!(
            fresh.exists(),
            "a temp file a running write may own was removed"
        );
        assert!(other.exists(), "another file's temp file was removed");
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "new\n");
    }

    /// Audit RX-CL-8: a person's write of a file another account (root)
    /// owns gave it back to that account, which only root may: EPERM, and
    /// the write failed. Root still keeps the owner; the person keeps the
    /// group when it is theirs to keep.
    #[test]
    fn a_file_another_account_owns_becomes_the_writers() {
        assert_eq!(owner_to_keep((1000, 1000), (0, 0)), Keep::Writers);
        assert_eq!(owner_to_keep((0, 0), (1000, 1000)), Keep::Owner(1000, 1000));
        assert_eq!(owner_to_keep((1000, 1000), (1000, 1000)), Keep::Same);
        assert_eq!(owner_to_keep((1000, 1000), (1000, 50)), Keep::Group(50));
    }

    /// The same with a real root-owned file, which needs `sudo -n` to make:
    /// run with `cargo test -- --ignored a_root_owned_file`.
    #[test]
    #[ignore = "needs passwordless sudo to make a root-owned file"]
    fn a_root_owned_file_in_the_persons_folder_is_replaced() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("simurvan-theme.ini");
        std::fs::write(&f, "old\n").unwrap();
        let chown = std::process::Command::new("sudo")
            .args(["-n", "chown", "0:0"])
            .arg(&f)
            .status()
            .unwrap();
        assert!(chown.success(), "sudo -n chown");
        write_atomic(&f, b"new\n", false).unwrap();
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "new\n");
        assert_ne!(std::fs::metadata(&f).unwrap().uid(), 0);
    }

    #[test]
    fn a_second_backup_never_replaces_the_first() {
        // Two `config init --force` in a row (audit RC-4), or two theme
        // changes over an edited file (audit RC-20).
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("system.toml");
        std::fs::write(&f, "first\n").unwrap();
        let b1 = write_atomic(&f, b"second\n", true).unwrap().unwrap();
        let b2 = write_atomic(&f, b"third\n", true).unwrap().unwrap();

        assert_ne!(b1, b2);
        assert_eq!(b1, d.path().join("system.toml.bak"));
        assert_eq!(std::fs::read_to_string(&b1).unwrap(), "first\n");
        assert_eq!(std::fs::read_to_string(&b2).unwrap(), "second\n");
        assert_eq!(std::fs::read_to_string(&f).unwrap(), "third\n");
        // The backup is the old file, not a name for the new one.
        std::fs::write(&f, "edited in place\n").unwrap();
        assert_eq!(std::fs::read_to_string(&b2).unwrap(), "second\n");
    }

    #[test]
    fn a_backup_keeps_the_old_files_mode() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("system.toml");
        std::fs::write(&f, "mine\n").unwrap();
        std::fs::set_permissions(&f, std::fs::Permissions::from_mode(0o600)).unwrap();
        let b = write_atomic(&f, b"new\n", true).unwrap().unwrap();
        let mode = std::fs::metadata(&b).unwrap().permissions().mode() & 0o7777;
        assert_eq!(mode, 0o600, "mode {mode:o}");
    }

    #[test]
    fn the_protected_symlinks_rule() {
        use super::may_follow;
        // A directory only its owner (1000) can write: every link.
        assert!(may_follow(2000, 0o40755, 1000, Some(0)));
        // `/tmp` (root's, 1777): another account's link is refused for
        // root, its owner's link and root's own are followed.
        assert!(!may_follow(1000, 0o41777, 0, Some(0)));
        assert!(may_follow(1000, 0o41777, 0, Some(1000)));
        assert!(may_follow(0, 0o41777, 0, Some(1000)));
        // Group-writable, not sticky: the same rule.
        assert!(!may_follow(1001, 0o40775, 1000, Some(0)));
        assert!(may_follow(1000, 0o40775, 1000, Some(0)));
        // The follower not known: only the directory owner's links.
        assert!(!may_follow(1001, 0o40777, 1000, None));
        assert!(may_follow(1000, 0o40777, 1000, None));
    }

    #[test]
    fn a_link_another_account_planted_in_tmp_is_not_followed() {
        // Root writes `--output /tmp/x.conf`, where someone left
        // `/tmp/x.conf -> /etc/shadow` (audit RC-4, ADR 0148). Seen from
        // a follower that is neither the link's owner nor /tmp's.
        use std::os::unix::fs::MetadataExt as _;
        let tmp = std::path::Path::new("/tmp");
        let t = std::fs::metadata(tmp).unwrap();
        let d = tempfile::tempdir().unwrap();
        let victim = d.path().join("victim");
        std::fs::write(&victim, "secret\n").unwrap();
        // A fresh name in /tmp itself (the directory under test), taken
        // from the temp dir's own unique name.
        let link = tmp.join(format!(
            "simurvan-rc4-{}",
            d.path().file_name().unwrap().to_string_lossy()
        ));
        std::os::unix::fs::symlink(&victim, &link).unwrap();
        let me = std::fs::symlink_metadata(&link).unwrap().uid();
        if t.mode() & 0o022 == 0 || t.uid() == me {
            // This /tmp is not shared, or is our own: no other owner.
            std::fs::remove_file(&link).unwrap();
            return;
        }
        let stranger = me.max(t.uid()) + 1;

        let refused = super::follow_symlinks_as(&link, Some(stranger));
        let followed = super::follow_symlinks_as(&link, Some(me));
        std::fs::remove_file(&link).unwrap();

        assert_eq!(
            refused.map_err(|e| e.kind()),
            Err(std::io::ErrorKind::PermissionDenied),
            "followed another account's link in /tmp"
        );
        assert_eq!(
            followed.unwrap(),
            victim,
            "its owner's own link is followed"
        );
        assert_eq!(std::fs::read_to_string(&victim).unwrap(), "secret\n");
    }

    #[test]
    fn nothing_is_left_beside_the_file() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("a.conf");
        write_atomic(&f, b"1\n", false).unwrap();
        write_atomic(&f, b"2\n", false).unwrap();
        let names: Vec<_> = std::fs::read_dir(d.path())
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        assert_eq!(names, ["a.conf"]);
    }

    /// ADR 0380 (audit TH-4): every panel's file goes through the one
    /// write. A dotfile manager's link stays a link; its target is written.
    #[test]
    fn write_text_writes_through_a_dotfile_link() {
        let d = tempfile::tempdir().unwrap();
        let repo = d.path().join("dotfiles/look.lua");
        std::fs::create_dir_all(repo.parent().unwrap()).unwrap();
        std::fs::write(&repo, "old\n").unwrap();
        let link = d.path().join("look.lua");
        std::os::unix::fs::symlink(&repo, &link).unwrap();
        super::write_text(&link, "new\n").unwrap();
        assert!(
            std::fs::symlink_metadata(&link)
                .unwrap()
                .file_type()
                .is_symlink()
        );
        assert_eq!(std::fs::read_to_string(&repo).unwrap(), "new\n");
    }

    /// The panels' old copies wrote a fixed `<name>.tmp` beside the file:
    /// a file of that name was lost, and two writers shared one temp file.
    /// Now each write has its own hidden temp name and leaves nothing.
    #[test]
    fn write_text_never_uses_a_fixed_temp_name() {
        let d = tempfile::tempdir().unwrap();
        let f = d.path().join("look.lua");
        let theirs = d.path().join("look.tmp");
        std::fs::write(&theirs, "someone's\n").unwrap();
        let writers: Vec<_> = (0..8)
            .map(|n| {
                let f = f.clone();
                std::thread::spawn(move || super::write_text(&f, &format!("{n}\n").repeat(4096)))
            })
            .collect();
        for w in writers {
            w.join().unwrap().unwrap();
        }
        // One writer's whole text, never a mix.
        let text = std::fs::read_to_string(&f).unwrap();
        let first = text.lines().next().unwrap();
        assert!(text.lines().all(|l| l == first) && text.lines().count() == 4096);
        assert_eq!(std::fs::read_to_string(&theirs).unwrap(), "someone's\n");
        let mut names: Vec<_> = std::fs::read_dir(d.path())
            .unwrap()
            .map(|e| e.unwrap().file_name())
            .collect();
        names.sort();
        assert_eq!(names, ["look.lua", "look.tmp"]);
    }
}

/// Audit RX-CL-1: under `sudo`, `config check` and `config get` read the
/// person's file as theirs. A link to a file they do not own and a FIFO
/// are refused at once (exit 1), never read or waited on.
#[cfg(test)]
mod read_for_owner_tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::{EXIT_FAILED, EXIT_IO, config_check, config_get};
    use std::os::unix::fs::MetadataExt as _;
    use std::process::ExitCode;

    #[test]
    fn a_link_to_a_file_the_person_does_not_own_and_a_fifo_are_refused() {
        let t = tempfile::tempdir().unwrap();
        let me = std::fs::metadata(t.path()).unwrap().uid();
        // A file of another account: the person is `me + 1`, so this one
        // (and the link to it, made by `me`) is not theirs.
        let secret = t.path().join("secret");
        std::fs::write(&secret, "schema_version = 1\nroot:$6$SECRET\n").unwrap();
        let link = t.path().join("system.toml");
        std::os::unix::fs::symlink(&secret, &link).unwrap();
        let fifo = t.path().join("fifo.toml");
        assert!(
            std::process::Command::new("mkfifo")
                .arg(&fifo)
                .status()
                .is_ok_and(|s| s.success())
        );
        let other = Some(me + 1);
        assert_eq!(config_check(&link, other), ExitCode::from(EXIT_FAILED));
        assert_eq!(
            config_get(&link, "schema_version", other),
            ExitCode::from(EXIT_FAILED)
        );
        // With no reader on its other end, a plain open would wait for ever.
        assert_eq!(config_check(&fifo, Some(me)), ExitCode::from(EXIT_FAILED));
        assert_eq!(
            config_get(&fifo, "schema_version", Some(me)),
            ExitCode::from(EXIT_FAILED)
        );
        // The person's own file is read; none is the defaults for `get`
        // and a missing file for `check`, as without sudo.
        let own = t.path().join("own.toml");
        std::fs::write(&own, simurvan_config::EXAMPLE).unwrap();
        assert_eq!(config_check(&own, Some(me)), ExitCode::SUCCESS);
        assert_eq!(
            config_get(&own, "schema_version", Some(me)),
            ExitCode::SUCCESS
        );
        let none = t.path().join("none.toml");
        assert_eq!(config_check(&none, Some(me)), ExitCode::from(EXIT_IO));
        assert_eq!(
            config_get(&none, "schema_version", Some(me)),
            ExitCode::SUCCESS
        );
    }
}

/// ADR 0187: a project is added from the shell, never in an editor.
#[cfg(test)]
mod project_add_tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::{toml_string, with_project};
    use std::path::Path;

    const AT: &str = "/home/a/.config/simurvan/system.toml";

    #[test]
    fn a_project_is_appended_and_the_rest_is_kept() {
        let config = "# mine\nschema_version = 1\n\n[appearance]\ntheme = \"night\" # night\n";
        let text = with_project(config, "web", Path::new("/home/a/web"), Path::new(AT)).unwrap();
        assert!(text.starts_with(config));
        assert!(text.ends_with("\n[[project]]\nname = \"web\"\npath = \"/home/a/web\"\n"));
        let l = simurvan_config::load_str(&text, Path::new(AT)).unwrap();
        assert_eq!(l.config.appearance.theme, "night");
    }

    #[test]
    fn no_file_is_a_new_one() {
        let text = with_project("", "web", Path::new("/w"), Path::new(AT)).unwrap();
        assert_eq!(
            text,
            "schema_version = 1\n\n[[project]]\nname = \"web\"\npath = \"/w\"\n"
        );
    }

    #[test]
    fn a_name_taken_or_not_valid_is_refused() {
        let one = with_project("", "web", Path::new("/w"), Path::new(AT)).unwrap();
        assert!(with_project(&one, "web", Path::new("/x"), Path::new(AT)).is_err());
        assert!(with_project("", "Web Site", Path::new("/w"), Path::new(AT)).is_err());
        assert!(with_project("not = [toml", "web", Path::new("/w"), Path::new(AT)).is_err());
    }

    #[test]
    fn a_folder_with_quotes_stays_one_string() {
        let odd = "/home/a/my \"best\" \\ app\u{7}";
        assert_eq!(
            toml_string(odd),
            "\"/home/a/my \\\"best\\\" \\\\ app\\u0007\""
        );
        let text = with_project("", "app", Path::new(odd), Path::new(AT)).unwrap();
        let l = simurvan_config::load_str(&text, Path::new(AT)).unwrap();
        assert_eq!(l.config.projects[0].path, Path::new(odd));
    }
}

/// `simurvan theme install <source>`: every folder or git address has a
/// slash or a colon and is copied by `local`; anything else is a community
/// theme's name (ADR 0420), installed by `community`.
fn install_cmd(
    source: &str,
    dry_run: bool,
    progress: bool,
    local: impl FnOnce(&str) -> ExitCode,
    community: impl FnOnce(&str, bool, bool) -> ExitCode,
) -> ExitCode {
    if source.contains(['/', ':']) || source.starts_with('.') {
        if dry_run {
            // A folder or git address is copied as it is; a dry run is for
            // a community theme (review on #517).
            eprintln!(
                "error: --dry-run is for a community theme's name; {source} would be installed, so nothing was done"
            );
            return ExitCode::from(EXIT_USAGE);
        }
        local(source)
    } else {
        community(source, dry_run, progress)
    }
}

#[cfg(test)]
mod update_run_tests {
    #![allow(
        clippy::panic,
        reason = "a test fails loudly on a parse it did not expect"
    )]
    use super::{Cli, UpdateRun, update_run};
    use clap::Parser;

    fn run_of(args: &[&str]) -> Option<UpdateRun> {
        let cli = Cli::try_parse_from(args).unwrap_or_else(|e| panic!("{args:?}: {e}"));
        update_run(&cli.command)
    }

    #[test]
    fn progress_never_turns_a_retry_into_a_full_update() {
        // Review on #397.
        assert_eq!(
            run_of(&["simurvan", "update", "--retry-pending", "-y", "--progress"]),
            Some(UpdateRun::RetryPending)
        );
        assert_eq!(
            run_of(&["simurvan", "update", "-y", "--progress"]),
            Some(UpdateRun::Run)
        );
        assert_eq!(
            run_of(&["simurvan", "update", "--retry-pending"]),
            Some(UpdateRun::RetryPending)
        );
    }
}

#[cfg(test)]
mod monitors_brightness_args_tests {
    #![allow(
        clippy::panic,
        reason = "a test fails loudly on a parse it did not expect"
    )]
    use super::{Cli, Command, MonitorsCmd};
    use clap::Parser;

    fn value_of(args: &[&str]) -> Option<String> {
        let cli = Cli::try_parse_from(args).unwrap_or_else(|e| panic!("{args:?}: {e}"));
        match cli.command {
            Command::Monitors(MonitorsCmd::Brightness { output, value }) => {
                assert_eq!(output, "DP-1");
                value
            }
            other => panic!("{args:?}: {other:?}"),
        }
    }

    #[test]
    fn a_step_down_is_a_value_not_an_option() {
        // CodeRabbit on #371: `-5` reaches the command as the value.
        assert_eq!(
            value_of(&["simurvan", "monitors", "brightness", "DP-1", "-5"]).as_deref(),
            Some("-5")
        );
        assert_eq!(
            value_of(&["simurvan", "monitors", "brightness", "DP-1", "+5"]).as_deref(),
            Some("+5")
        );
        assert_eq!(
            value_of(&["simurvan", "monitors", "brightness", "DP-1", "40"]).as_deref(),
            Some("40")
        );
        assert_eq!(
            value_of(&["simurvan", "monitors", "brightness", "DP-1"]),
            None
        );
    }
}

#[cfg(test)]
mod copy_own_files_tests {
    #![allow(
        clippy::unwrap_used,
        reason = "a test fails loudly on a broken fixture"
    )]
    use super::copy_own_files;

    /// review on #414: a picture that cannot be copied fails the copy,
    /// so the staged theme is thrown away, never kept without it.
    #[test]
    fn a_picture_that_cannot_be_copied_fails_the_copy() {
        let from = tempfile::tempdir().unwrap();
        let into = tempfile::tempdir().unwrap();
        let mut base = simurvan_theme::builtin("night").unwrap().unwrap();
        base.dir = Some(from.path().to_path_buf());
        base.pictures = vec![
            from.path()
                .join("wallpapers/1-gone.jpg")
                .display()
                .to_string(),
        ];
        let why = copy_own_files(&base, into.path()).unwrap_err();
        assert!(why.contains("1-gone.jpg"), "{why}");
    }
}

#[cfg(test)]
mod theme_install_args_tests {
    #![allow(
        clippy::panic,
        reason = "a test fails loudly on a parse it did not expect"
    )]
    use super::{Cli, Command, EXIT_USAGE, ExitCode, ThemeCmd, install_cmd};
    use clap::Parser;

    /// The menu asks `theme catalog --json` (ADR 0420, review on #517):
    /// the flag is taken, the page is JSON either way.
    #[test]
    fn the_catalog_takes_json() {
        let args = ["simurvan", "theme", "catalog", "--json", "--offline"];
        let cli = Cli::try_parse_from(args).unwrap_or_else(|e| panic!("{args:?}: {e}"));
        assert!(matches!(
            cli.command,
            Command::Theme(ThemeCmd::Catalog { offline: true, .. })
        ));
    }

    /// `--dry-run` is for a community theme: with a folder or a git
    /// address it is refused, never a real install (review on #517).
    #[test]
    fn a_dry_run_of_a_folder_or_address_is_refused() {
        for source in ["./forest", "/tmp/forest", "https://github.com/a/b"] {
            let mut copied = false;
            let code = install_cmd(
                source,
                true,
                false,
                |_| {
                    copied = true;
                    ExitCode::SUCCESS
                },
                |_, _, _| ExitCode::SUCCESS,
            );
            assert!(!copied, "{source}: installed for real");
            assert_eq!(code, ExitCode::from(EXIT_USAGE), "{source}");
        }
        let mut copied = false;
        let code = install_cmd(
            "./forest",
            false,
            false,
            |_| {
                copied = true;
                ExitCode::SUCCESS
            },
            |_, _, _| ExitCode::FAILURE,
        );
        assert!(copied);
        assert_eq!(code, ExitCode::SUCCESS);
    }
}
