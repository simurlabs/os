//! ADR 0398, Saman's acceptance test (2026-12-31): a theme folder copied
//! into ~/.config/simurvan/themes/ (with `cp -r`, as a file manager does)
//! is in the switcher's list at once, with no command; one renamed or
//! removed leaves it as fast; one still being copied shows once its theme
//! file reads. The switcher reads `simurvan theme list --json --watch`,
//! which is run here as the shell runs it.
//!
//! Nothing here sleeps to wait: each step waits on the next line the
//! watcher writes, and `BOUND` is only how long a broken watcher is waited
//! on before the test fails.

#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use std::io::{BufRead as _, BufReader};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

/// How long a step may take before the watcher is called broken.
const BOUND: Duration = Duration::from_secs(20);

struct Watch {
    child: Child,
    lines: mpsc::Receiver<String>,
}

impl Watch {
    fn start(home: &Path) -> Self {
        let mut child = Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(["theme", "list", "--json", "--watch"])
            .env("HOME", home)
            .env("XDG_CONFIG_HOME", home.join(".config"))
            .env("XDG_STATE_HOME", home.join(".local/state"))
            // The installed themes (ADR 0418) are the home's own copy,
            // never the machine's.
            .env("SIMURVAN_SHARE_THEMES", home.join("share/simurvan/themes"))
            .env_remove("WAYLAND_DISPLAY")
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .expect("run simurvan theme list --watch");
        let out = child.stdout.take().expect("stdout");
        let (tx, lines) = mpsc::channel();
        std::thread::spawn(move || {
            for l in BufReader::new(out).lines().map_while(Result::ok) {
                if tx.send(l).is_err() {
                    break;
                }
            }
        });
        Self { child, lines }
    }

    /// The next list the watcher writes, every card.
    fn cards(&self) -> Vec<serde_json::Value> {
        let l = self
            .lines
            .recv_timeout(BOUND)
            .expect("the watcher wrote the list within the bound");
        let v: serde_json::Value = serde_json::from_str(&l).expect("a line of JSON");
        v.as_array().expect("a list").clone()
    }

    /// The lists the watcher writes, until one is as `want` says; that one.
    fn until_cards(&self, want: impl Fn(&[serde_json::Value]) -> bool) -> Vec<serde_json::Value> {
        let start = Instant::now();
        loop {
            let cards = self.cards();
            if want(&cards) {
                return cards;
            }
            assert!(start.elapsed() < BOUND, "never seen");
        }
    }

    /// One's own themes in the next list the watcher writes.
    fn next(&self) -> Vec<String> {
        let mut own: Vec<String> = self
            .cards()
            .iter()
            .filter(|t| t["own"] == true)
            .map(|t| t["name"].as_str().unwrap_or_default().to_owned())
            .collect();
        own.sort();
        own
    }

    /// The lists the watcher writes, until one is as `want` says.
    fn until(&self, want: impl Fn(&[String]) -> bool) -> Vec<String> {
        let start = Instant::now();
        loop {
            let names = self.next();
            if want(&names) {
                return names;
            }
            assert!(start.elapsed() < BOUND, "never seen: {names:?}");
        }
    }
}

impl Drop for Watch {
    fn drop(&mut self) {
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

fn theme_toml(name: &str) -> String {
    format!(
        "name = \"{name}\"\n\n[seed]\nbase   = \"#141A17\"\ntext   = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n"
    )
}

/// A theme folder made outside, as one downloads or makes it: its theme
/// file, a picture and things a theme maker keeps beside them.
fn made(at: &Path, name: &str) -> PathBuf {
    let dir = at.join(name);
    std::fs::create_dir_all(dir.join("wallpapers")).unwrap();
    std::fs::write(dir.join("theme.toml"), theme_toml(name)).unwrap();
    std::fs::write(dir.join("wallpapers/1-moss.jpg"), b"jpeg").unwrap();
    std::fs::write(dir.join("NOTES.md"), "my notes\n").unwrap();
    std::fs::write(dir.join("preview.jpg"), b"jpeg").unwrap();
    dir
}

fn has(names: &[String], n: &str) -> bool {
    names.iter().any(|x| x == n)
}

#[test]
fn a_folder_copied_in_is_in_the_list_at_once_and_leaves_as_fast() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    // The first list: the built-in themes, none of one's own (the folder
    // is made, empty, so a theme dropped in later is seen).
    assert_eq!(w.next(), Vec::<String>::new());
    assert!(own.is_dir());

    // Copied in with cp -r, as a file manager does: in the list at once.
    let src = made(outside.path(), "forest");
    let start = Instant::now();
    let ok = Command::new("cp")
        .arg("-r")
        .arg(&src)
        .arg(&own)
        .status()
        .unwrap();
    assert!(ok.success());
    let names = w.until(|n| has(n, "forest"));
    assert_eq!(names, ["forest"]);
    assert!(start.elapsed() < BOUND);

    // Renamed: under its new name (the folder's name is the theme's).
    std::fs::rename(own.join("forest"), own.join("woods")).unwrap();
    let names = w.until(|n| has(n, "woods"));
    assert_eq!(names, ["woods"]);

    // Removed: gone from the list.
    std::fs::remove_dir_all(own.join("woods")).unwrap();
    w.until(<[String]>::is_empty);
}

#[test]
fn a_folder_still_being_copied_shows_once_its_theme_file_reads() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());

    // A slow copy: the folder and half of its theme file are there.
    let slow = own.join("slow");
    std::fs::create_dir_all(slow.join("wallpapers")).unwrap();
    std::fs::write(slow.join("wallpapers/1-slow.jpg"), b"jpeg").unwrap();
    let whole = theme_toml("slow");
    let half = &whole[..whole.len() / 2];
    std::fs::write(slow.join("theme.toml"), half).unwrap();
    // Another theme arrives whole after it: once it is listed, every
    // change before it has been read, and the half one is not offered.
    let probe = made(outside.path(), "probe");
    std::fs::rename(&probe, own.join("probe")).unwrap();
    let names = w.until(|n| has(n, "probe"));
    assert!(!has(&names, "slow"), "{names:?}");

    // The rest of the file arrives: now it is offered.
    std::fs::write(slow.join("theme.toml"), &whole).unwrap();
    let names = w.until(|n| has(n, "slow"));
    assert_eq!(names, ["probe", "slow"]);
}

/// Saman (2027-01-01): a theme one builds oneself and drops as a folder
/// into ~/.config/simurvan/themes/ is in the room's list at once, however
/// it arrives: a folder made empty and filled after (its theme file
/// written last, as one writes it by hand), a folder built elsewhere and
/// moved in (`mv`), and a folder dropped in after ~/.config/simurvan/
/// itself was removed and made again with `mkdir -p`.
#[test]
fn a_theme_one_builds_and_drops_in_is_in_the_list_at_once() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());

    // Made empty, then filled: listed once its theme file is there.
    let mine = own.join("mine");
    std::fs::create_dir(&mine).unwrap();
    std::fs::create_dir(mine.join("wallpapers")).unwrap();
    std::fs::write(mine.join("wallpapers/1-mine.jpg"), b"jpeg").unwrap();
    std::fs::write(mine.join("theme.toml"), theme_toml("mine")).unwrap();
    assert_eq!(w.until(|n| has(n, "mine")), ["mine"]);

    // Built elsewhere and moved in.
    let built = made(outside.path(), "built");
    std::fs::rename(&built, own.join("built")).unwrap();
    assert_eq!(w.until(|n| has(n, "built")), ["built", "mine"]);

    // ~/.config/simurvan/ removed whole, made again, a theme dropped in.
    std::fs::remove_dir_all(home.path().join(".config/simurvan")).unwrap();
    w.until(<[String]>::is_empty);
    std::fs::create_dir_all(&own).unwrap();
    let again = made(outside.path(), "again");
    std::fs::rename(&again, own.join("again")).unwrap();
    assert_eq!(w.until(|n| has(n, "again")), ["again"]);
}

/// The themes folder itself removed and made again (a theme collection
/// put back from a backup), or moved away and another put in its place:
/// the watcher still follows the folder at its name.
#[test]
fn the_themes_folder_removed_or_moved_and_made_again_is_still_followed() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());
    let src = made(outside.path(), "forest");
    let cp = |from: &Path, to: &Path| {
        let ok = Command::new("cp").arg("-r").arg(from).arg(to).status();
        assert!(ok.unwrap().success());
    };
    cp(&src, &own);
    w.until(|n| has(n, "forest"));

    // Removed whole: its themes leave the list.
    std::fs::remove_dir_all(&own).unwrap();
    w.until(<[String]>::is_empty);
    // Made again, and a theme copied in: in the list at once.
    std::fs::create_dir(&own).unwrap();
    let moss = made(outside.path(), "moss");
    cp(&moss, &own);
    assert_eq!(w.until(|n| has(n, "moss")), ["moss"]);

    // Moved away: gone; a folder put in its place is followed, not the
    // one moved away.
    std::fs::rename(&own, home.path().join(".config/simurvan/themes.old")).unwrap();
    w.until(<[String]>::is_empty);
    let fresh = made(outside.path(), "fresh");
    std::fs::create_dir(outside.path().join("set")).unwrap();
    std::fs::rename(&fresh, outside.path().join("set/fresh")).unwrap();
    std::fs::rename(outside.path().join("set"), &own).unwrap();
    assert_eq!(w.until(|n| has(n, "fresh")), ["fresh"]);
    let ferns = made(outside.path(), "ferns");
    cp(&ferns, &own);
    assert_eq!(w.until(|n| has(n, "ferns")), ["ferns", "fresh"]);
    // A change in the folder moved away is not in the list.
    let old = home.path().join(".config/simurvan/themes.old");
    std::fs::remove_dir_all(old.join("moss")).unwrap();
    std::fs::remove_dir_all(own.join("ferns")).unwrap();
    assert_eq!(w.until(|n| !has(n, "ferns")), ["fresh"]);
}

/// The card of `name` in `cards`, if listed.
fn card<'a>(cards: &'a [serde_json::Value], name: &str) -> Option<&'a serde_json::Value> {
    cards.iter().find(|c| c["name"] == name)
}

fn stamp_of(cards: &[serde_json::Value], name: &str) -> Option<String> {
    card(cards, name).and_then(|c| c["stamp"].as_str().map(str::to_owned))
}

/// Greptile on #484: a change to a theme its card does not show (its
/// motion, its shader's speed) is still a new list, with a new stamp for
/// that theme alone, so the Themes room renders it again; before, the
/// list's text was the same and nothing was written.
#[test]
fn an_edit_the_card_does_not_show_is_a_new_stamp_for_that_theme_alone() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());
    std::fs::rename(made(outside.path(), "moss"), own.join("moss")).unwrap();
    std::fs::rename(made(outside.path(), "fern"), own.join("fern")).unwrap();
    let before = w.until_cards(|c| card(c, "moss").is_some() && card(c, "fern").is_some());
    let (moss, fern) = (stamp_of(&before, "moss"), stamp_of(&before, "fern"));
    assert!(moss.is_some() && fern.is_some(), "every card has a stamp");
    let night = stamp_of(&before, "night");
    assert!(night.is_some(), "a built-in's card has one too");
    // Only how fast its background moves: nothing the card shows.
    let file = own.join("moss/theme.toml");
    let text = std::fs::read_to_string(&file).unwrap();
    std::fs::write(&file, format!("{text}\n[motion]\nfps = 10\n")).unwrap();
    let after = w.until_cards(|c| stamp_of(c, "moss") != moss);
    let mut was = card(&before, "moss").unwrap().clone();
    let mut now = card(&after, "moss").expect("moss still reads").clone();
    was["stamp"] = serde_json::Value::Null;
    now["stamp"] = serde_json::Value::Null;
    assert_eq!(was, now, "the card shows nothing else that changed");
    assert_eq!(stamp_of(&after, "fern"), fern, "fern did not change");
    assert_eq!(stamp_of(&after, "night"), night, "night did not change");
}

/// Greptile on #484: `theme.strict` in system.toml decides which themes
/// the room offers, so turning it on or off is a new list at once: a theme
/// that does not read leaves when it is turned on and comes back when it
/// is turned off.
#[test]
fn turning_theme_strict_on_or_off_is_a_new_list_at_once() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let config = home.path().join(".config/simurvan");
    let own = config.join("themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());
    let faint = made(outside.path(), "faint");
    let text = std::fs::read_to_string(faint.join("theme.toml")).unwrap();
    std::fs::write(
        faint.join("theme.toml"),
        format!("{text}\n[colors]\nmuted = \"#2A302C\"\n"),
    )
    .unwrap();
    std::fs::rename(&faint, own.join("faint")).unwrap();
    w.until(|n| has(n, "faint"));
    // Written as simurvan writes it: a new file put in place.
    let put = |strict: bool| {
        let tmp = config.join(".system.toml.new");
        std::fs::write(
            &tmp,
            format!("schema_version = 1\n[theme]\nstrict = {strict}\n"),
        )
        .unwrap();
        std::fs::rename(&tmp, config.join("system.toml")).unwrap();
    };
    put(true);
    w.until(|n| !has(n, "faint"));
    put(false);
    w.until(|n| has(n, "faint"));
    // And written in place, as an editor may.
    std::fs::write(
        config.join("system.toml"),
        "schema_version = 1\n[theme]\nstrict = true\n",
    )
    .unwrap();
    w.until(|n| !has(n, "faint"));
}

/// Greptile on #484: a theme folder kept elsewhere and linked into the
/// themes folder is listed, and followed as one kept there is: an edit to
/// it is a new list with its new colours.
#[test]
fn a_linked_theme_folder_is_followed_like_one_kept_there() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());
    let kept = made(outside.path(), "moss");
    std::os::unix::fs::symlink(&kept, own.join("moss")).unwrap();
    let before = w.until_cards(|c| card(c, "moss").is_some());
    let accent = card(&before, "moss").unwrap()["colors"]["accent"].clone();
    let text = std::fs::read_to_string(kept.join("theme.toml")).unwrap();
    std::fs::write(kept.join("theme.toml"), text.replace("#7FD1A0", "#D1A07F")).unwrap();
    let after = w.until_cards(|c| card(c, "moss").is_some_and(|m| m["colors"]["accent"] != accent));
    assert_ne!(stamp_of(&after, "moss"), stamp_of(&before, "moss"));
}

/// ADR 0418: a theme a package installs beside the built-in ones is in
/// the list at once, with no restart, as one of one's own is, even when
/// its folder was not there when the watcher started (made with its
/// parents, as the first package makes it); updated, its card is new; the
/// package removed, it leaves the list.
#[test]
fn a_theme_a_package_installs_is_in_the_list_at_once() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let share = home.path().join("share/simurvan/themes");
    let w = Watch::start(home.path());
    let first = w.cards();
    assert!(card(&first, "glade").is_none());
    std::fs::create_dir_all(&share).unwrap();

    let src = made(outside.path(), "glade");
    let ok = Command::new("cp")
        .arg("-r")
        .arg(&src)
        .arg(&share)
        .status()
        .unwrap();
    assert!(ok.success());
    let before = w.until_cards(|c| card(c, "glade").is_some());
    let glade = card(&before, "glade").unwrap();
    assert_eq!(glade["own"], false);
    assert_eq!(own_among(&before), Vec::<String>::new());

    let text = std::fs::read_to_string(share.join("glade/theme.toml")).unwrap();
    std::fs::write(
        share.join("glade/theme.toml"),
        text.replace("#7FD1A0", "#D1A07F"),
    )
    .unwrap();
    let accent = glade["colors"]["accent"].clone();
    let after =
        w.until_cards(|c| card(c, "glade").is_some_and(|g| g["colors"]["accent"] != accent));
    assert_ne!(stamp_of(&after, "glade"), stamp_of(&before, "glade"));

    std::fs::remove_dir_all(share.join("glade")).unwrap();
    w.until_cards(|c| card(c, "glade").is_none());
}

/// Greptile on #512: the folder watched above the installed themes'
/// folder while that is not made yet, moved away and another put in its
/// place holding a theme, is followed: the theme is in the list at once.
/// Before, the watch stayed on the folder moved away and nothing woke.
#[test]
fn a_folder_above_the_installed_themes_replaced_is_followed() {
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let above = home.path().join("share");
    std::fs::create_dir(&above).unwrap();
    let w = Watch::start(home.path());
    assert!(card(&w.cards(), "glade").is_none());
    std::fs::rename(&above, home.path().join("share.old")).unwrap();
    let set = outside.path().join("share");
    made(&set.join("simurvan/themes"), "glade");
    std::fs::rename(&set, &above).unwrap();
    let cards = w.until_cards(|c| card(c, "glade").is_some());
    assert_eq!(card(&cards, "glade").unwrap()["own"], false);
}

/// One's own themes among `cards`.
fn own_among(cards: &[serde_json::Value]) -> Vec<String> {
    cards
        .iter()
        .filter(|t| t["own"] == true)
        .map(|t| t["name"].as_str().unwrap_or_default().to_owned())
        .collect()
}

/// Greptile on #484: a theme that could not be read for its permissions
/// comes into the list once it can be: a chmod changes no size and no
/// time of change of its data, so the stamp holds the file's permissions
/// and its ctime too.
#[test]
fn a_theme_made_readable_again_comes_into_the_list() {
    use std::os::unix::fs::PermissionsExt as _;
    let home = tempfile::tempdir().unwrap();
    let outside = tempfile::tempdir().unwrap();
    let own = home.path().join(".config/simurvan/themes");
    let w = Watch::start(home.path());
    assert_eq!(w.next(), Vec::<String>::new());
    let moss = made(outside.path(), "moss");
    std::fs::set_permissions(
        moss.join("theme.toml"),
        std::fs::Permissions::from_mode(0o000),
    )
    .unwrap();
    std::fs::rename(&moss, own.join("moss")).unwrap();
    let file = own.join("moss/theme.toml");
    // Unreadable, it is no theme (root reads it all the same): a theme
    // that reads, moved in after it, brings the list that says so.
    let unreadable = std::fs::read(&file).is_err();
    std::fs::rename(made(outside.path(), "fern"), own.join("fern")).unwrap();
    let first = w.until_cards(|c| card(c, "fern").is_some());
    assert_eq!(card(&first, "moss").is_none(), unreadable);
    std::fs::set_permissions(&file, std::fs::Permissions::from_mode(0o644)).unwrap();
    // Readable now: in the list (as root, the list is new all the same:
    // the stamp holds its permissions).
    let after = w.until_cards(|c| stamp_of(c, "moss") != stamp_of(&first, "moss"));
    assert!(card(&after, "moss").is_some());
}

/// Whether process `pid` has ended (gone, or a zombie no one reaped yet).
fn ended(pid: u32) -> bool {
    std::fs::read_to_string(format!("/proc/{pid}/stat")).map_or(true, |s| {
        s.rsplit_once(") ")
            .is_some_and(|(_, rest)| rest.starts_with('Z') || rest.starts_with('X'))
    })
}

/// CI on #484: the shell killed or restarted while nothing in the themes
/// changed left its watcher behind, asleep on the folders for good (a line
/// is written only on a change, so no write ever failed to say the reader
/// left); under strace, `shell_live_test.sh` waited on it until its time
/// ran out. The watcher now ends with the process that started it.
#[test]
fn the_watcher_ends_with_the_shell_that_started_it() {
    let home = tempfile::tempdir().unwrap();
    // A shell standing for the real one: it starts the watcher, says its
    // number, and stays until it is killed.
    let mut shell = Command::new("sh")
        .args([
            "-c",
            "\"$0\" theme list --json --watch >/dev/null 2>&1 & echo $!; exec sleep 600",
            env!("CARGO_BIN_EXE_simurvan"),
        ])
        .env("HOME", home.path())
        .env("XDG_CONFIG_HOME", home.path().join(".config"))
        .env("XDG_STATE_HOME", home.path().join(".local/state"))
        .env_remove("WAYLAND_DISPLAY")
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .expect("run sh");
    let mut line = String::new();
    BufReader::new(shell.stdout.take().expect("stdout"))
        .read_line(&mut line)
        .expect("the watcher's number");
    let watcher: u32 = line.trim().parse().expect("a number");
    // Up and asleep on the themes folder it made.
    let start = Instant::now();
    while !home.path().join(".config/simurvan/themes").is_dir() {
        assert!(start.elapsed() < BOUND, "the watcher never started");
        std::thread::sleep(Duration::from_millis(20));
    }
    std::thread::sleep(Duration::from_millis(300));
    assert!(!ended(watcher), "the watcher stays while the shell does");
    shell.kill().unwrap();
    shell.wait().unwrap();
    let start = Instant::now();
    while !ended(watcher) && start.elapsed() < BOUND {
        std::thread::sleep(Duration::from_millis(20));
    }
    let left = !ended(watcher);
    if left {
        let _ = Command::new("kill").arg(watcher.to_string()).status();
    }
    assert!(!left, "the watcher ended with the shell that started it");
}
