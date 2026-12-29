//! Tests of `simurvan layouts` (ADR 0370).
#![allow(clippy::expect_used, clippy::unwrap_used, clippy::panic)]

use super::*;
use std::cell::RefCell;

const SYSTEM: &str = include_str!("../../../shell/settings/layouts.json");

#[test]
fn five_layouts_each_on_a_built_in_engine() {
    let names: Vec<&str> = Layout::ALL.iter().map(|l| l.name()).collect();
    assert_eq!(names, ["tile", "main", "scroll", "stack", "float"]);
    let engines: Vec<&str> = Layout::ALL.iter().map(|l| l.engine()).collect();
    assert_eq!(
        engines,
        ["dwindle", "master", "scrolling", "monocle", "dwindle"]
    );
    let titles: Vec<&str> = Layout::ALL.iter().map(|l| l.title()).collect();
    assert_eq!(titles, ["Tile", "Main", "Scroll", "Stack", "Float"]);
    for l in Layout::ALL {
        assert_eq!(Layout::parse(l.name()), Some(l));
    }
}

#[test]
fn a_name_it_does_not_know_is_tile() {
    assert_eq!(Layout::parse("spiral"), None);
    assert_eq!(Layout::or_tile("spiral"), Layout::Tile);
    assert_eq!(Layout::or_tile(""), Layout::Tile);
    assert_eq!(Layout::or_tile("scroll"), Layout::Scroll);
}

#[test]
fn the_state_keeps_each_workspaces_pick_and_reads_a_broken_file_as_empty() {
    let s = State::parse(r#"{"version": 1, "workspaces": {"1": "scroll", "3": "spiral"}}"#);
    assert_eq!(s.pick("1"), Some(Layout::Scroll));
    assert_eq!(s.pick("3"), Some(Layout::Tile), "unknown: Tile");
    assert_eq!(s.pick("2"), None);
    let again = State::parse(&s.to_json());
    assert_eq!(again.pick("1"), Some(Layout::Scroll));
    assert_eq!(State::parse("not json {").pick("1"), None);
    assert_eq!(State::parse("[1, 2]").pick("1"), None);
    assert_eq!(
        State::parse(r#"{"workspaces": {"1": 5}}"#).pick("1"),
        Some(Layout::Tile)
    );
}

#[test]
fn a_workspace_is_named_by_its_bare_id_only() {
    assert_eq!(workspace_id("3"), Ok("3".to_owned()));
    assert_eq!(workspace_id("10"), Ok("10".to_owned()));
    for bad in [
        "0",
        "-1",
        "name:web",
        "3\")os.exit(",
        "",
        "1.5",
        "special:scratch",
        "03x",
    ] {
        assert!(workspace_id(bad).is_err(), "{bad}");
    }
}

#[test]
fn the_settings_layer_defaults_and_a_later_layer_wins_key_by_key() {
    let s = settings_from(&[SYSTEM]);
    assert_eq!(s.wide, Layout::Scroll);
    assert_eq!(s.tall, Layout::Main);
    assert_eq!(s.other, Layout::Tile);
    assert_eq!(s.single, Single::Centred);
    assert!(s.dialogs);
    assert_eq!(s.bar, Bar::Always);
    let s = settings_from(&[
        SYSTEM,
        r#"{"tall": "tile"}"#,
        "broken {",
        r#"{"wide": "spiral", "bar": "changed", "single": "full", "dialogs": false}"#,
    ]);
    assert_eq!(s.tall, Layout::Tile, "the machine's layer");
    assert_eq!(s.wide, Layout::Tile, "a layout it does not know is Tile");
    assert_eq!(s.bar, Bar::Changed);
    assert_eq!(s.single, Single::Full);
    assert!(!s.dialogs);
}

#[test]
fn a_change_merges_into_the_users_layer_and_never_over_a_broken_file() {
    let c = Change {
        bar: Some(Bar::Never),
        ..Change::default()
    };
    let out = merge_user(None, c).expect("a new layer");
    let v: serde_json::Value = serde_json::from_str(&out).expect("JSON");
    assert_eq!(v["bar"], "never");
    let out = merge_user(
        Some(r#"{"// note": "mine", "wide": "tile"}"#),
        Change {
            tall: Some(Layout::Stack),
            dialogs: Some(false),
            single: Some(Single::Full),
            ..Change::default()
        },
    )
    .expect("merged");
    let v: serde_json::Value = serde_json::from_str(&out).expect("JSON");
    assert_eq!(v["// note"], "mine");
    assert_eq!(v["wide"], "tile");
    assert_eq!(v["tall"], "stack");
    assert_eq!(v["dialogs"], false);
    assert_eq!(v["single"], "full");
    assert!(merge_user(Some("broken {"), c).is_err());
    assert!(merge_user(Some("[1]"), c).is_err());
    assert!(
        merge_user(Some(""), c).is_ok(),
        "an empty file is an empty layer"
    );
}

#[test]
fn the_pick_goes_to_lua_by_one_function_with_the_bare_id() {
    assert_eq!(
        eval_code("3", Layout::Scroll),
        r#"simurvan_layout_set("3", "scroll")"#
    );
}

const WORKSPACES: &str = r#"[
  {"id": 1, "name": "1", "monitor": "eDP-1", "windows": 2, "tiledLayout": "scrolling"},
  {"id": 3, "name": "3", "monitor": "eDP-1", "windows": 1, "tiledLayout": "dwindle"},
  {"id": -98, "name": "special:scratch", "monitor": "eDP-1", "windows": 0, "tiledLayout": "dwindle"}
]"#;
const CLIENTS: &str = r#"[
  {"address": "0xa", "floating": true, "workspace": {"id": 3, "name": "3"}},
  {"address": "0xb", "floating": false, "workspace": {"id": 1, "name": "1"}}
]"#;

#[test]
fn hyprland_is_read_back_for_the_workspace() {
    assert_eq!(tiled_layout(WORKSPACES, "1").as_deref(), Some("scrolling"));
    assert_eq!(tiled_layout(WORKSPACES, "2"), None);
    assert_eq!(tiled_layout("garbage", "1"), None);
    assert_eq!(tiled_windows(CLIENTS, "1"), 1);
    assert_eq!(tiled_windows(CLIENTS, "3"), 0);
    assert_eq!(seen(Layout::Scroll, WORKSPACES, CLIENTS, "1"), Seen::Holds);
    assert_eq!(
        seen(Layout::Main, WORKSPACES, CLIENTS, "1"),
        Seen::Other("scrolling".to_owned())
    );
    assert_eq!(seen(Layout::Float, WORKSPACES, CLIENTS, "3"), Seen::Holds);
    assert_eq!(
        seen(Layout::Float, WORKSPACES, CLIENTS, "1"),
        Seen::Other("scrolling".to_owned())
    );
    assert_eq!(seen(Layout::Tile, WORKSPACES, CLIENTS, "2"), Seen::Absent);
}

/// A stand-in Hyprland: `layout_after` says what a workspace's tiled
/// layout is after each eval (None: the workspace is not there).
type Answer = Box<dyn Fn(&str) -> Option<String>>;
struct Fake {
    evals: RefCell<Vec<String>>,
    answer: Answer,
    fails: bool,
    /// How many of the next reads of the workspaces fail.
    read_fails: RefCell<u32>,
}
impl std::fmt::Debug for Fake {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Fake")
            .field("evals", &self.evals)
            .finish_non_exhaustive()
    }
}
impl Fake {
    fn new(answer: impl Fn(&str) -> Option<String> + 'static) -> Self {
        Self {
            evals: RefCell::new(Vec::new()),
            answer: Box::new(answer),
            fails: false,
            read_fails: RefCell::new(0),
        }
    }
    fn last(&self) -> String {
        self.evals.borrow().last().cloned().unwrap_or_default()
    }
}
impl Hypr for Fake {
    fn eval(&mut self, code: &str) -> Result<(), String> {
        self.evals.borrow_mut().push(code.to_owned());
        if self.fails {
            Err("Couldn't connect to Hyprland".to_owned())
        } else {
            Ok(())
        }
    }
    fn workspaces(&mut self) -> Result<String, String> {
        {
            let mut n = self.read_fails.borrow_mut();
            if *n > 0 {
                *n -= 1;
                return Err("Hyprland did not answer".to_owned());
            }
        }
        let last = self.last();
        Ok(match (self.answer)(&last) {
            Some(l) => format!(r#"[{{"id": 3, "tiledLayout": "{l}"}}]"#),
            None => "[]".to_owned(),
        })
    }
    fn clients(&mut self) -> Result<String, String> {
        Ok("[]".to_owned())
    }
}

fn state_at(dir: &std::path::Path, text: &str) -> std::path::PathBuf {
    let p = dir.join("simurvan/layouts.json");
    std::fs::create_dir_all(dir.join("simurvan")).expect("mkdir");
    std::fs::write(&p, text).expect("write");
    p
}

#[test]
fn set_keeps_the_pick_applies_it_and_reads_it_back() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"1": "main"}}"#);
    let mut h = Fake::new(|code| {
        Some(
            if code.contains("scroll") {
                "scrolling"
            } else {
                "dwindle"
            }
            .to_owned(),
        )
    });
    assert_eq!(set_with(&mut h, &p, "3", Layout::Scroll, 3), Outcome::Set);
    assert_eq!(
        h.evals.borrow().as_slice(),
        [r#"simurvan_layout_set("3", "scroll")"#]
    );
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Scroll));
    assert_eq!(s.pick("1"), Some(Layout::Main), "other picks kept");
}

#[test]
fn a_switch_that_does_not_hold_is_undone_whole() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "main"}}"#);
    // This Hyprland never takes scrolling (a future rename).
    let mut h = Fake::new(|code| {
        Some(
            if code.contains("main") {
                "master"
            } else {
                "dwindle"
            }
            .to_owned(),
        )
    });
    assert_eq!(
        set_with(&mut h, &p, "3", Layout::Scroll, 2),
        Outcome::Reverted {
            wanted: Layout::Scroll,
            kept: Layout::Main
        }
    );
    assert_eq!(
        h.last(),
        r#"simurvan_layout_set("3", "main")"#,
        "the one before, applied again"
    );
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Main), "never half switched");
}

#[test]
fn when_the_one_before_does_not_hold_either_it_is_tile() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "stack"}}"#);
    let mut h = Fake::new(|_| Some("dwindle".to_owned()));
    assert_eq!(
        set_with(&mut h, &p, "3", Layout::Scroll, 2),
        Outcome::Reverted {
            wanted: Layout::Scroll,
            kept: Layout::Tile
        }
    );
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Tile));
}

#[test]
fn a_workspace_not_made_yet_takes_the_pick_when_it_is() {
    let t = tempfile::tempdir().expect("temp");
    let p = t.path().join("simurvan/layouts.json");
    let mut h = Fake::new(|_| None);
    assert_eq!(set_with(&mut h, &p, "3", Layout::Stack, 2), Outcome::Later);
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Stack));
}

#[test]
fn hyprland_not_answering_changes_nothing() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "main"}}"#);
    let mut h = Fake::new(|_| Some("scrolling".to_owned()));
    h.fails = true;
    assert!(matches!(
        set_with(&mut h, &p, "3", Layout::Scroll, 2),
        Outcome::Failed(_)
    ));
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Main));
}

#[test]
fn adopt_keeps_a_screens_layout_only_where_there_is_no_pick() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"1": "main"}}"#);
    assert_eq!(adopt_with(&p, "1", Layout::Scroll), Ok(false));
    assert_eq!(adopt_with(&p, "2", Layout::Scroll), Ok(true));
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("1"), Some(Layout::Main));
    assert_eq!(s.pick("2"), Some(Layout::Scroll));
}

#[test]
fn one_owner_at_a_time() {
    let t = tempfile::tempdir().expect("temp");
    let p = t.path().join("simurvan/layouts.json");
    let held = lock(&p).expect("first");
    let again = std::fs::OpenOptions::new()
        .write(true)
        .open(lock_path(&p))
        .expect("open");
    assert!(again.try_lock().is_err(), "the lock is held");
    drop(held);
    assert!(again.try_lock().is_ok(), "and free once dropped");
}

#[test]
fn the_notice_says_what_was_kept_in_plain_words() {
    let (title, body) = notice(Layout::Scroll, Layout::Main, "3");
    assert_eq!(title, "Scroll didn't switch on");
    assert_eq!(body, "Workspace 3 stays in Main.");
}

// CodeRabbit and Greptile on #429: Hyprland took the switch but the read
// back failed; the layout before is put back live too, not only in the
// file, and the error says so.
#[test]
fn a_read_back_that_fails_puts_the_layout_before_back_live() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "main"}}"#);
    let mut h = Fake::new(|code| {
        Some(
            if code.contains("main") {
                "master"
            } else {
                "scrolling"
            }
            .to_owned(),
        )
    });
    *h.read_fails.borrow_mut() = 1;
    assert!(matches!(
        set_with(&mut h, &p, "3", Layout::Scroll, 2),
        Outcome::Failed(_)
    ));
    assert_eq!(
        h.last(),
        r#"simurvan_layout_set("3", "main")"#,
        "the one before, applied again live"
    );
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Main));
}

#[test]
fn a_read_back_that_keeps_failing_says_the_layout_before_was_not_put_back() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "main"}}"#);
    let mut h = Fake::new(|_| Some("scrolling".to_owned()));
    *h.read_fails.borrow_mut() = 100;
    match set_with(&mut h, &p, "3", Layout::Scroll, 2) {
        Outcome::Failed(e) => assert!(e.contains("not put back"), "{e}"),
        o => panic!("{o:?}"),
    }
}

// CodeRabbit on #429: when neither the layout before nor Tile holds,
// it is a failure, never a Tile it did not see; the file keeps the one
// before.
#[test]
fn when_no_layout_holds_it_fails_and_never_claims_tile() {
    let t = tempfile::tempdir().expect("temp");
    let p = state_at(t.path(), r#"{"version": 1, "workspaces": {"3": "stack"}}"#);
    let mut h = Fake::new(|_| Some("master".to_owned()));
    assert!(matches!(
        set_with(&mut h, &p, "3", Layout::Scroll, 2),
        Outcome::Failed(_)
    ));
    let s = State::parse(&std::fs::read_to_string(&p).expect("read"));
    assert_eq!(s.pick("3"), Some(Layout::Stack));
}
