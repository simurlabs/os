//! `simurvan layouts` (ADR 0370): not built yet; the tests say what it does.

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Layout {
    Tile,
    Main,
    Scroll,
    Stack,
    Float,
}
impl Layout {
    pub const ALL: [Self; 5] = [Self::Tile, Self::Main, Self::Scroll, Self::Stack, Self::Float];
    pub fn parse(_s: &str) -> Option<Self> {
        None
    }
    pub fn or_tile(_s: &str) -> Self {
        Self::Float
    }
    pub const fn name(self) -> &'static str {
        ""
    }
    pub const fn engine(self) -> &'static str {
        ""
    }
    pub const fn title(self) -> &'static str {
        ""
    }
}
#[derive(Debug, Default)]
pub struct State {
    pub workspaces: BTreeMap<String, String>,
}
impl State {
    pub fn parse(_t: &str) -> Self {
        Self::default()
    }
    pub fn pick(&self, _ws: &str) -> Option<Layout> {
        None
    }
    pub fn to_json(&self) -> String {
        String::new()
    }
}
pub fn workspace_id(s: &str) -> Result<String, String> {
    Ok(s.to_owned())
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Single {
    Centred,
    Full,
}
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Bar {
    Always,
    Changed,
    Never,
}
#[derive(Debug)]
pub struct Settings {
    pub wide: Layout,
    pub tall: Layout,
    pub other: Layout,
    pub single: Single,
    pub dialogs: bool,
    pub bar: Bar,
}
pub fn settings_from(_l: &[&str]) -> Settings {
    Settings { wide: Layout::Tile, tall: Layout::Tile, other: Layout::Tile, single: Single::Full, dialogs: false, bar: Bar::Never }
}
#[derive(Debug, Default)]
pub struct Change {
    pub wide: Option<Layout>,
    pub tall: Option<Layout>,
    pub other: Option<Layout>,
    pub single: Option<Single>,
    pub dialogs: Option<bool>,
    pub bar: Option<Bar>,
}
pub fn merge_user(_u: Option<&str>, _c: &Change) -> Result<String, String> {
    Err(String::new())
}
pub fn eval_code(_ws: &str, _l: Layout) -> String {
    String::new()
}
pub fn tiled_layout(_w: &str, _ws: &str) -> Option<String> {
    None
}
pub fn tiled_windows(_c: &str, _ws: &str) -> usize {
    9
}
#[derive(Debug, PartialEq, Eq)]
pub enum Seen {
    Absent,
    Holds,
    Other(String),
}
pub fn seen(_l: Layout, _w: &str, _c: &str, _ws: &str) -> Seen {
    Seen::Absent
}
pub trait Hypr {
    fn eval(&mut self, code: &str) -> Result<(), String>;
    fn workspaces(&mut self) -> Result<String, String>;
    fn clients(&mut self) -> Result<String, String>;
}
#[derive(Debug, PartialEq, Eq)]
pub enum Outcome {
    Set,
    Later,
    Reverted { wanted: Layout, kept: Layout },
    Failed(String),
}
pub fn set_with(_h: &mut impl Hypr, _p: &Path, _ws: &str, _l: Layout, _tries: u32) -> Outcome {
    Outcome::Failed(String::new())
}
pub fn adopt_with(_p: &Path, _ws: &str, _l: Layout) -> Result<bool, String> {
    Err(String::new())
}
pub fn lock_path(p: &Path) -> PathBuf {
    p.to_path_buf()
}
pub fn lock(_p: &Path) -> std::io::Result<std::fs::File> {
    Err(std::io::Error::other("not built"))
}
pub fn notice(_w: Layout, _k: Layout, _ws: &str) -> (String, String) {
    (String::new(), String::new())
}

#[cfg(test)]
#[path = "layouts_tests.rs"]
mod tests;
