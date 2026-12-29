//! `simurvan layouts` (ADR 0370): each workspace's window layout, the one
//! owner of the choice.
//!
//! Five layouts with plain names: Tile, Main, Scroll and Stack are engines
//! built into the Hyprland Simurvan ships (dwindle, master, scrolling,
//! monocle); Float is our own mode, made of window rules by
//! `hypr/layouts.lua`. Each workspace keeps its pick, by its bare number,
//! in `$XDG_STATE_HOME/simurvan/layouts.json`; every read of the config
//! puts them back, since a rule `hyprctl eval` adds is gone after
//! `hyprctl reload`.
//!
//! `set` takes a lock, keeps the pick, applies it through the Lua
//! module's `simurvan_layout_set`, and reads Hyprland back (`hyprctl -j
//! workspaces`, `tiledLayout`). A switch that did not hold is undone whole:
//! the layout before comes back (Tile when that one does not hold either)
//! and one calm notice says so. A name it does not know is Tile.
//!
//! The screens' layouts, one window on a wide screen, the dialogs and the
//! bar's glyph are a settings layer like the shell's (ADR 0028):
//! `shell/settings/layouts.json`, then `/etc/simurvan/layouts.json`, then
//! `~/.config/simurvan/layouts.json`; `config` merges a change into the
//! user's layer, every other key kept, never over a file it cannot read.

use crate::{EXIT_FAILED, EXIT_IO, EXIT_USAGE};
use serde::{Deserialize, Serialize};
use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// One of the five layouts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layout {
    Tile,
    Main,
    Scroll,
    Stack,
    Float,
}

impl Layout {
    /// In the order the switch steps through them.
    pub const ALL: [Self; 5] = [
        Self::Tile,
        Self::Main,
        Self::Scroll,
        Self::Stack,
        Self::Float,
    ];

    /// The layout by its name, or None for a name it does not know.
    pub fn parse(s: &str) -> Option<Self> {
        Self::ALL.into_iter().find(|l| l.name() == s)
    }
    /// A name it does not know is Tile.
    pub fn or_tile(s: &str) -> Self {
        Self::parse(s).unwrap_or(Self::Tile)
    }
    /// The name kept in files and said on the command line.
    pub const fn name(self) -> &'static str {
        match self {
            Self::Tile => "tile",
            Self::Main => "main",
            Self::Scroll => "scroll",
            Self::Stack => "stack",
            Self::Float => "float",
        }
    }
    /// Hyprland's tiled engine for it (Float floats over dwindle).
    pub const fn engine(self) -> &'static str {
        match self {
            Self::Tile | Self::Float => "dwindle",
            Self::Main => "master",
            Self::Scroll => "scrolling",
            Self::Stack => "monocle",
        }
    }
    /// The name a person reads.
    pub const fn title(self) -> &'static str {
        match self {
            Self::Tile => "Tile",
            Self::Main => "Main",
            Self::Scroll => "Scroll",
            Self::Stack => "Stack",
            Self::Float => "Float",
        }
    }
}

/// Every workspace's pick, as kept in the state file.
#[derive(Debug, Default, Clone, Serialize, Deserialize)]
pub struct State {
    #[serde(default = "one")]
    pub version: u32,
    /// Workspace number to layout name.
    #[serde(default)]
    pub workspaces: BTreeMap<String, serde_json::Value>,
}

const fn one() -> u32 {
    1
}

impl State {
    /// The state file's text; a broken file is no picks.
    pub fn parse(text: &str) -> Self {
        serde_json::from_str::<Self>(text).unwrap_or_default()
    }
    /// A workspace's pick: a name it does not know (or not a name) is Tile.
    pub fn pick(&self, ws: &str) -> Option<Layout> {
        self.workspaces
            .get(ws)
            .map(|v| v.as_str().map_or(Layout::Tile, Layout::or_tile))
    }
    pub fn put(&mut self, ws: &str, l: Layout) {
        self.version = 1;
        self.workspaces
            .insert(ws.to_owned(), serde_json::Value::from(l.name()));
    }
    pub fn to_json(&self) -> String {
        let mut s = serde_json::to_string_pretty(self).unwrap_or_else(|_| "{}".to_owned());
        s.push('\n');
        s
    }
}

/// A workspace by its bare number (1 and up); Hyprland 0.57 no longer
/// matches a `name:` selector in a workspace rule.
pub fn workspace_id(s: &str) -> Result<String, String> {
    if !s.is_empty() && s.bytes().all(|b| b.is_ascii_digit()) && !s.starts_with('0') && s.len() <= 9
    {
        Ok(s.to_owned())
    } else {
        Err(format!("{s}: a workspace is a number, 1 and up"))
    }
}

/// One window on a wide screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Single {
    /// Centred at 16:9.
    Centred,
    /// The whole width.
    Full,
}

impl Single {
    pub const fn name(self) -> &'static str {
        match self {
            Self::Centred => "centred",
            Self::Full => "full",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "centred" => Some(Self::Centred),
            "full" => Some(Self::Full),
            _ => None,
        }
    }
}

/// When the bar shows the layout's glyph.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bar {
    Always,
    /// Only while a workspace is not on its screen's layout.
    Changed,
    Never,
}

impl Bar {
    pub const fn name(self) -> &'static str {
        match self {
            Self::Always => "always",
            Self::Changed => "changed",
            Self::Never => "never",
        }
    }
    pub fn parse(s: &str) -> Option<Self> {
        match s {
            "always" => Some(Self::Always),
            "changed" => Some(Self::Changed),
            "never" => Some(Self::Never),
            _ => None,
        }
    }
}

/// The settings, every layer read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "one switch, read back as JSON"
)]
pub struct Settings {
    pub wide: Layout,
    pub tall: Layout,
    pub other: Layout,
    pub single: Single,
    pub dialogs: bool,
    pub bar: Bar,
}

/// The layers' texts, system first; a later one wins key by key. A broken
/// layer is skipped; a screen layout it does not know is Tile, any other
/// value it does not know leaves the one before. The defaults are the
/// system layer's (`shell/settings/layouts.json`): what stands here is
/// only for a system without it.
pub fn settings_from(layers: &[&str]) -> Settings {
    let mut s = Settings {
        wide: Layout::Tile,
        tall: Layout::Tile,
        other: Layout::Tile,
        single: Single::Full,
        dialogs: true,
        bar: Bar::Always,
    };
    for text in layers {
        let Ok(serde_json::Value::Object(o)) = serde_json::from_str::<serde_json::Value>(text)
        else {
            continue;
        };
        let layout = |k: &str, was: Layout| {
            o.get(k)
                .map_or(was, |v| v.as_str().map_or(Layout::Tile, Layout::or_tile))
        };
        s.wide = layout("wide", s.wide);
        s.tall = layout("tall", s.tall);
        s.other = layout("other", s.other);
        if let Some(v) = o
            .get("single")
            .and_then(|v| v.as_str())
            .and_then(Single::parse)
        {
            s.single = v;
        }
        if let Some(v) = o.get("dialogs").and_then(serde_json::Value::as_bool) {
            s.dialogs = v;
        }
        if let Some(v) = o.get("bar").and_then(|v| v.as_str()).and_then(Bar::parse) {
            s.bar = v;
        }
    }
    s
}

/// What `config` changes; what is not given stays.
#[derive(Debug, Default, Clone, Copy)]
pub struct Change {
    pub wide: Option<Layout>,
    pub tall: Option<Layout>,
    pub other: Option<Layout>,
    pub single: Option<Single>,
    pub dialogs: Option<bool>,
    pub bar: Option<Bar>,
}

/// The user's layer with the change merged in, every other key kept. An
/// empty or missing file is an empty layer; a file that is not a JSON
/// object is never written over.
pub fn merge_user(user: Option<&str>, c: Change) -> Result<String, String> {
    let mut o = match user.map(str::trim) {
        None | Some("") => serde_json::Map::new(),
        Some(t) => match serde_json::from_str::<serde_json::Value>(t) {
            Ok(serde_json::Value::Object(o)) => o,
            _ => return Err("is there but is not a JSON object; not writing over it".to_owned()),
        },
    };
    let mut put = |k: &str, v: serde_json::Value| {
        o.insert(k.to_owned(), v);
    };
    if let Some(l) = c.wide {
        put("wide", l.name().into());
    }
    if let Some(l) = c.tall {
        put("tall", l.name().into());
    }
    if let Some(l) = c.other {
        put("other", l.name().into());
    }
    if let Some(v) = c.single {
        put("single", v.name().into());
    }
    if let Some(v) = c.dialogs {
        put("dialogs", v.into());
    }
    if let Some(v) = c.bar {
        put("bar", v.name().into());
    }
    let mut s =
        serde_json::to_string_pretty(&serde_json::Value::Object(o)).map_err(|e| e.to_string())?;
    s.push('\n');
    Ok(s)
}

/// The Lua the pick reaches Hyprland by.
pub fn eval_code(ws: &str, l: Layout) -> String {
    format!("simurvan_layout_set(\"{ws}\", \"{}\")", l.name())
}

#[derive(Debug, Deserialize)]
struct Workspace {
    #[serde(default)]
    id: i64,
    #[serde(default, rename = "tiledLayout")]
    tiled_layout: String,
}

#[derive(Debug, Deserialize)]
struct Client {
    #[serde(default)]
    floating: bool,
    #[serde(default)]
    workspace: ClientWorkspace,
}
#[derive(Debug, Default, Deserialize)]
struct ClientWorkspace {
    #[serde(default)]
    id: i64,
}

/// The workspace's tiled layout as `hyprctl -j workspaces` says, or None
/// when the workspace is not there (yet).
pub fn tiled_layout(workspaces_json: &str, ws: &str) -> Option<String> {
    let id: i64 = ws.parse().ok()?;
    serde_json::from_str::<Vec<Workspace>>(workspaces_json)
        .ok()?
        .into_iter()
        .find(|w| w.id == id)
        .map(|w| w.tiled_layout)
}

/// How many windows on the workspace are tiled (`hyprctl -j clients`).
pub fn tiled_windows(clients_json: &str, ws: &str) -> usize {
    let Ok(id) = ws.parse::<i64>() else {
        return 0;
    };
    serde_json::from_str::<Vec<Client>>(clients_json).map_or(0, |cs| {
        cs.iter()
            .filter(|c| c.workspace.id == id && !c.floating)
            .count()
    })
}

/// What Hyprland shows after a switch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Seen {
    /// The workspace is not there: it takes the pick when it is made.
    Absent,
    /// The layout holds.
    Holds,
    /// Something else: the tiled engine Hyprland reports.
    Other(String),
}

/// Whether `l` holds on the workspace. Float holds when no window there is
/// tiled any more.
pub fn seen(l: Layout, workspaces_json: &str, clients_json: &str, ws: &str) -> Seen {
    let Some(engine) = tiled_layout(workspaces_json, ws) else {
        return Seen::Absent;
    };
    if engine != l.engine() {
        return Seen::Other(engine);
    }
    if l == Layout::Float && tiled_windows(clients_json, ws) > 0 {
        return Seen::Other(engine);
    }
    Seen::Holds
}

/// Hyprland, as `set` needs it.
pub trait Hypr {
    /// Runs Lua in Hyprland; an answer other than "ok" is an error.
    fn eval(&mut self, code: &str) -> Result<(), String>;
    fn workspaces(&mut self) -> Result<String, String>;
    fn clients(&mut self) -> Result<String, String>;
}

/// How a `set` ended.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Outcome {
    /// Kept, applied and read back.
    Set,
    /// Kept; the workspace is not there yet and takes it when made.
    Later,
    /// The switch did not hold and was undone whole.
    Reverted { wanted: Layout, kept: Layout },
    /// Hyprland did not take it; nothing changed.
    Failed(String),
}

/// The lock beside the state file.
pub fn lock_path(state: &Path) -> PathBuf {
    state.with_extension("lock")
}

/// One owner at a time: the lock beside the state file, held until the
/// file returned is dropped.
pub fn lock(state: &Path) -> std::io::Result<std::fs::File> {
    let path = lock_path(state);
    if let Some(dir) = path.parent() {
        std::fs::create_dir_all(dir)?;
    }
    let f = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(&path)?;
    f.lock()?;
    Ok(f)
}

fn read_state(path: &Path) -> State {
    std::fs::read_to_string(path)
        .map(|t| State::parse(&t))
        .unwrap_or_default()
}

fn write_state(path: &Path, s: &State) -> Result<(), String> {
    crate::keyboard_panel::write_atomic(path, &s.to_json())
        .map_err(|e| format!("{}: {e}", path.display()))
}

/// Applies `l` and reads it back, up to `tries` times (Hyprland lays the
/// workspace out again on its next refresh).
fn apply(h: &mut impl Hypr, ws: &str, l: Layout, tries: u32) -> Result<Seen, String> {
    h.eval(&eval_code(ws, l))?;
    let mut last = Seen::Absent;
    for i in 0..tries.max(1) {
        if i > 0 {
            std::thread::sleep(std::time::Duration::from_millis(40));
        }
        let w = h.workspaces()?;
        let c = if l == Layout::Float {
            h.clients()?
        } else {
            String::from("[]")
        };
        last = seen(l, &w, &c, ws);
        if !matches!(last, Seen::Other(_)) {
            return Ok(last);
        }
    }
    Ok(last)
}

/// `set` with a Hyprland given: lock, keep, apply, read back, and revert
/// (the layout before, else Tile) when it did not hold.
pub fn set_with(h: &mut impl Hypr, state_path: &Path, ws: &str, l: Layout, tries: u32) -> Outcome {
    let _held = match lock(state_path) {
        Ok(f) => f,
        Err(e) => return Outcome::Failed(format!("{}: {e}", lock_path(state_path).display())),
    };
    let mut state = read_state(state_path);
    let before = state.pick(ws);
    state.put(ws, l);
    if let Err(e) = write_state(state_path, &state) {
        return Outcome::Failed(e);
    }
    let undo = |state: &mut State| {
        match before {
            Some(b) => state.put(ws, b),
            None => {
                state.workspaces.remove(ws);
            }
        }
        let _ = write_state(state_path, state);
    };
    match apply(h, ws, l, tries) {
        Err(e) => {
            // Hyprland may have taken it before the read back failed: the
            // one before is put back live too, and said when it was not.
            undo(&mut state);
            let back = before.unwrap_or(Layout::Tile);
            if back != l && !matches!(apply(h, ws, back, tries), Ok(Seen::Holds | Seen::Absent)) {
                return Outcome::Failed(format!(
                    "{e}; the layout before ({}) was not put back",
                    back.title()
                ));
            }
            Outcome::Failed(e)
        }
        Ok(Seen::Holds) => Outcome::Set,
        Ok(Seen::Absent) => Outcome::Later,
        Ok(Seen::Other(_)) => {
            // The one before, else Tile, each read back; never half
            // switched, and never a Tile it did not see.
            let mut attempted = Vec::new();
            for kept in [before.unwrap_or(Layout::Tile), Layout::Tile] {
                if kept == l || attempted.contains(&kept) {
                    continue;
                }
                attempted.push(kept);
                if matches!(apply(h, ws, kept, tries), Ok(Seen::Holds | Seen::Absent)) {
                    state.put(ws, kept);
                    let _ = write_state(state_path, &state);
                    return Outcome::Reverted { wanted: l, kept };
                }
            }
            undo(&mut state);
            Outcome::Failed(format!(
                "{} did not hold, and no layout before it could be put back",
                l.title()
            ))
        }
    }
}

/// `adopt`: keeps a new workspace's screen layout, only where there is no
/// pick. True when kept.
pub fn adopt_with(state_path: &Path, ws: &str, l: Layout) -> Result<bool, String> {
    let _held =
        lock(state_path).map_err(|e| format!("{}: {e}", lock_path(state_path).display()))?;
    let mut state = read_state(state_path);
    if state.pick(ws).is_some() {
        return Ok(false);
    }
    state.put(ws, l);
    write_state(state_path, &state)?;
    Ok(true)
}

/// The one notice a switch that did not hold gives.
pub fn notice(wanted: Layout, kept: Layout, ws: &str) -> (String, String) {
    (
        format!("{} didn't switch on", wanted.title()),
        format!("Workspace {ws} stays in {}.", kept.title()),
    )
}

// ------------------------------------------------------------ commands

fn env_dir(name: &str, fallback: &str) -> Option<PathBuf> {
    match std::env::var_os(name) {
        Some(v) if !v.is_empty() => Some(PathBuf::from(v)),
        _ => std::env::var_os("HOME").map(|h| PathBuf::from(h).join(fallback)),
    }
}

/// `$XDG_STATE_HOME/simurvan/layouts.json`.
pub fn state_file() -> Option<PathBuf> {
    env_dir("XDG_STATE_HOME", ".local/state").map(|d| d.join("simurvan/layouts.json"))
}

fn user_layer() -> Option<PathBuf> {
    env_dir("XDG_CONFIG_HOME", ".config").map(|d| d.join("simurvan/layouts.json"))
}

fn layer_paths() -> Vec<PathBuf> {
    let root = std::env::var("SIMURVAN_ROOT").unwrap_or_default();
    let mut v = vec![
        PathBuf::from(format!(
            "{root}/usr/share/simurvan/shell/settings/layouts.json"
        )),
        PathBuf::from(format!("{root}/etc/simurvan/layouts.json")),
    ];
    if let Some(u) = user_layer() {
        v.push(u);
    }
    v
}

fn settings() -> Settings {
    let texts: Vec<String> = layer_paths()
        .iter()
        .filter_map(|p| std::fs::read_to_string(p).ok())
        .collect();
    let refs: Vec<&str> = texts.iter().map(String::as_str).collect();
    settings_from(&refs)
}

#[derive(Debug)]
struct Hyprctl;

impl Hypr for Hyprctl {
    fn eval(&mut self, code: &str) -> Result<(), String> {
        let out = crate::keyboard_panel::hyprctl(&["eval", code])
            .map_err(|_| "Hyprland did not answer".to_owned())?;
        if out.trim() == "ok" {
            Ok(())
        } else {
            Err(format!("Hyprland: {}", out.trim()))
        }
    }
    fn workspaces(&mut self) -> Result<String, String> {
        crate::keyboard_panel::hyprctl(&["-j", "workspaces"])
            .map_err(|_| "Hyprland did not answer".to_owned())
    }
    fn clients(&mut self) -> Result<String, String> {
        crate::keyboard_panel::hyprctl(&["-j", "clients"])
            .map_err(|_| "Hyprland did not answer".to_owned())
    }
}

fn say_notice(wanted: Layout, kept: Layout, ws: &str) {
    let (title, body) = notice(wanted, kept, ws);
    crate::tell(&format!("error: {title}. {body}\n"));
    let _ = std::process::Command::new("notify-send")
        .args(["-a", "Simurvan", &title, &body])
        .status();
}

fn focused_workspace() -> Option<String> {
    #[derive(Deserialize)]
    struct Active {
        id: i64,
    }
    let out = crate::keyboard_panel::hyprctl(&["-j", "activeworkspace"]).ok()?;
    let a: Active = serde_json::from_str(&out).ok()?;
    (a.id > 0).then(|| a.id.to_string())
}

/// `simurvan layouts get`: the settings and every pick, as JSON.
pub fn get() -> ExitCode {
    let s = settings();
    let state = state_file().map(|p| read_state(&p)).unwrap_or_default();
    let picks: BTreeMap<String, &str> = state
        .workspaces
        .keys()
        .filter_map(|k| state.pick(k).map(|l| (k.clone(), l.name())))
        .collect();
    let v = serde_json::json!({
        "settings": {
            "wide": s.wide.name(),
            "tall": s.tall.name(),
            "other": s.other.name(),
            "single": s.single.name(),
            "dialogs": s.dialogs,
            "bar": s.bar.name(),
        },
        "workspaces": picks,
        "focused": focused_workspace(),
    });
    match crate::emit_or_say(true, &format!("{v}\n")) {
        Ok(()) => ExitCode::SUCCESS,
        Err(c) => c,
    }
}

/// `simurvan layouts set [--workspace N] LAYOUT`.
pub fn set(workspace: Option<&str>, layout: &str) -> ExitCode {
    let Some(l) = Layout::parse(layout) else {
        crate::tell(&format!(
            "error: {layout}: a layout is tile, main, scroll, stack or float\n"
        ));
        return ExitCode::from(EXIT_USAGE);
    };
    let Some(w) = workspace.map(str::to_owned).or_else(focused_workspace) else {
        crate::tell("error: no workspace given, and Hyprland did not say which is in front\n");
        return ExitCode::from(EXIT_USAGE);
    };
    let ws = match workspace_id(&w) {
        Ok(w) => w,
        Err(e) => {
            crate::tell(&format!("error: {e}\n"));
            return ExitCode::from(EXIT_USAGE);
        }
    };
    let Some(path) = state_file() else {
        crate::tell("error: no home folder for the state file\n");
        return ExitCode::from(EXIT_IO);
    };
    match set_with(&mut Hyprctl, &path, &ws, l, 10) {
        Outcome::Set | Outcome::Later => ExitCode::SUCCESS,
        Outcome::Reverted { wanted, kept } => {
            say_notice(wanted, kept, &ws);
            ExitCode::from(EXIT_FAILED)
        }
        Outcome::Failed(e) => {
            crate::tell(&format!("error: {e}\n"));
            ExitCode::from(EXIT_FAILED)
        }
    }
}

/// `simurvan layouts adopt N LAYOUT` (the Lua module, for a new workspace).
pub fn adopt(workspace: &str, layout: &str) -> ExitCode {
    let ws = match workspace_id(workspace) {
        Ok(w) => w,
        Err(e) => {
            crate::tell(&format!("error: {e}\n"));
            return ExitCode::from(EXIT_USAGE);
        }
    };
    let Some(path) = state_file() else {
        return ExitCode::from(EXIT_IO);
    };
    match adopt_with(&path, &ws, Layout::or_tile(layout)) {
        Ok(_) => ExitCode::SUCCESS,
        Err(e) => {
            crate::tell(&format!("error: {e}\n"));
            ExitCode::from(EXIT_IO)
        }
    }
}

/// `simurvan layouts config ...`: merged into the user's layer, then the
/// Lua module reads the dialogs and one window on a wide screen again.
pub fn config(c: Change) -> ExitCode {
    let Some(path) = user_layer() else {
        crate::tell("error: no home folder for ~/.config/simurvan/layouts.json\n");
        return ExitCode::from(EXIT_IO);
    };
    let Some(state) = state_file() else {
        return ExitCode::from(EXIT_IO);
    };
    let _held = match lock(&state) {
        Ok(f) => f,
        Err(e) => {
            crate::tell(&format!("error: {e}\n"));
            return ExitCode::from(EXIT_IO);
        }
    };
    let now = match std::fs::read_to_string(&path) {
        Ok(t) => Some(t),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => None,
        Err(e) => {
            crate::tell(&format!("error: {}: {e}\n", path.display()));
            return ExitCode::from(EXIT_IO);
        }
    };
    let text = match merge_user(now.as_deref(), c) {
        Ok(t) => t,
        Err(e) => {
            crate::tell(&format!("error: {}: {e}\n", path.display()));
            return ExitCode::from(EXIT_FAILED);
        }
    };
    if let Err(e) = crate::keyboard_panel::write_atomic(&path, &text) {
        crate::tell(&format!("error: {}: {e}\n", path.display()));
        return ExitCode::from(EXIT_IO);
    }
    // Kept either way; Hyprland not running reads it at its next start.
    let _ = Hyprctl.eval("simurvan.layout.reread()");
    ExitCode::SUCCESS
}

#[cfg(test)]
#[path = "layouts_tests.rs"]
mod tests;
