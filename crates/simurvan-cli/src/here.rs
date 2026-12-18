//! `simurvan here -- <program> [args...]` (ADR 0219): start a program in
//! the folder of the window in front.
//!
//! The terminal key (SUPER+Return) starts the terminal in the folder the
//! Files window in front shows, or the folder the terminal in front is in;
//! with `--show` the folder is also given as the last argument, so the
//! Files key (SUPER+E) opens Files on the terminal's folder. Anything else
//! in front, or any doubt, is the home folder.
//!
//! Nothing here is run through a shell: the folder is read from Hyprland,
//! Files' own D-Bus property and the kernel's process files, checked to be
//! a folder, and the program is started with it as its working directory.

use crate::EXIT_USAGE;
use serde_json::Value;
use simurvan_system::Exec;
use std::os::unix::process::CommandExt;
use std::path::{Path, PathBuf};
use std::process::{Command, ExitCode};
use std::time::Duration;

/// How long Hyprland and Files get to answer before the home folder is used.
const ASK_LIMIT: Duration = Duration::from_secs(2);
/// The window class Files (Nautilus) gives its windows.
const FILES_CLASS: &str = "org.gnome.Nautilus";

/// The window in front, as Hyprland says.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Window {
    pub class: String,
    pub title: String,
    pub pid: u32,
}

/// `hyprctl activewindow -j`: the window in front; none when no window is
/// in front (Hyprland answers `{}`) or the answer is not JSON.
pub fn parse_window(json: &str) -> Option<Window> {
    let v: Value = serde_json::from_str(json).ok()?;
    let class = v.get("class")?.as_str()?.to_owned();
    let title = v
        .get("title")
        .and_then(Value::as_str)
        .unwrap_or_default()
        .to_owned();
    let pid = v
        .get("pid")
        .and_then(Value::as_i64)
        .and_then(|p| u32::try_from(p).ok())
        .unwrap_or(0);
    Some(Window { class, title, pid })
}

/// `file:///home/a/My%20Files` → `/home/a/My Files`. Other schemes (sftp,
/// trash, recent) are not folders a program can start in: none.
pub fn local_path(uri: &str) -> Option<PathBuf> {
    let rest = uri.strip_prefix("file://")?;
    if !rest.starts_with('/') {
        return None; // file://host/... names another machine
    }
    let bytes = rest.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        if bytes[i] == b'%' && i + 2 < bytes.len() {
            let hex = std::str::from_utf8(&bytes[i + 1..i + 3]).ok()?;
            out.push(u8::from_str_radix(hex, 16).ok()?);
            i += 3;
        } else if bytes[i] == b'%' {
            return None;
        } else {
            out.push(bytes[i]);
            i += 1;
        }
    }
    let s = String::from_utf8(out).ok()?;
    if s.split('/').any(|part| part == "..") {
        return None;
    }
    Some(PathBuf::from(s))
}

/// The windows Files has open and the folders each shows, from
/// `busctl --json=short get-property ... OpenWindowsWithLocations`
/// (`{"type":"a{sas}","data":{"/org/gnome/Nautilus/window/2":["file:///..."]}}`),
/// newest window first.
pub fn parse_files_windows(json: &str) -> Vec<(u64, Vec<String>)> {
    let Ok(v) = serde_json::from_str::<Value>(json) else {
        return Vec::new();
    };
    let Some(map) = v.get("data").and_then(Value::as_object) else {
        return Vec::new();
    };
    let mut wins: Vec<(u64, Vec<String>)> = map
        .iter()
        .map(|(path, locs)| {
            let n = path
                .rsplit('/')
                .next()
                .and_then(|n| n.parse().ok())
                .unwrap_or(0);
            let locs = locs
                .as_array()
                .map(|a| {
                    a.iter()
                        .filter_map(Value::as_str)
                        .map(str::to_owned)
                        .collect()
                })
                .unwrap_or_default();
            (n, locs)
        })
        .collect();
    wins.sort_by_key(|w| std::cmp::Reverse(w.0));
    wins
}

/// The folder the Files window titled `title` shows. Files names its window
/// after the folder, so the folder whose name is the title is the one; the
/// newest window wins when two folders share a name. With one window
/// showing one folder, that folder whatever the title. Otherwise none.
pub fn files_folder(windows: &[(u64, Vec<String>)], title: &str) -> Option<PathBuf> {
    let local: Vec<PathBuf> = windows
        .iter()
        .flat_map(|(_, locs)| locs.iter().filter_map(|u| local_path(u)))
        .collect();
    let named = local
        .iter()
        .find(|p| !title.is_empty() && p.file_name().is_some_and(|n| n.to_string_lossy() == title));
    if let Some(p) = named {
        return Some(p.clone());
    }
    match windows {
        [(_, locs)] if locs.len() == 1 => local_path(&locs[0]),
        _ => None,
    }
}

/// Where `/proc` and `/etc` are: `/` on a machine, a folder in tests.
#[derive(Debug, Clone)]
pub struct Root(pub PathBuf);

impl Root {
    fn at(&self, path: &str) -> PathBuf {
        self.0.join(path.trim_start_matches('/'))
    }
    fn read(&self, path: &str) -> String {
        std::fs::read_to_string(self.at(path)).unwrap_or_default()
    }
    fn link(&self, path: &str) -> Option<PathBuf> {
        std::fs::read_link(self.at(path)).ok()
    }
}

/// `/proc/<pid>/stat` after the name: (session, `tty_nr`).
pub fn session_and_tty(stat: &str) -> Option<(u32, i64)> {
    let rest = &stat[stat.rfind(')')? + 1..];
    let f: Vec<&str> = rest.split_whitespace().collect();
    // state ppid pgrp session tty_nr
    Some((f.get(3)?.parse().ok()?, f.get(4)?.parse().ok()?))
}

/// The folder the shell of the terminal `pid` is in: the terminal's newest
/// child, when it leads its own session on a terminal and is a shell
/// `/etc/shells` lists. A program some other app started (a browser's
/// helper) is not, so that app gets the home folder.
pub fn shell_folder(root: &Root, pid: u32) -> Option<PathBuf> {
    let tasks = std::fs::read_dir(root.at(&format!("/proc/{pid}/task"))).ok()?;
    let newest = tasks
        .filter_map(Result::ok)
        .flat_map(|t| {
            std::fs::read_to_string(t.path().join("children"))
                .unwrap_or_default()
                .split_whitespace()
                .filter_map(|c| c.parse::<u32>().ok())
                .collect::<Vec<_>>()
        })
        .max()?;
    let (session, tty) = session_and_tty(&root.read(&format!("/proc/{newest}/stat")))?;
    if session != newest || tty == 0 {
        return None;
    }
    let exe = root.link(&format!("/proc/{newest}/exe"))?;
    let shells = root.read("/etc/shells");
    let listed = shells
        .lines()
        .map(str::trim)
        .any(|l| !l.starts_with('#') && Path::new(l) == exe);
    if !listed {
        return None;
    }
    root.link(&format!("/proc/{newest}/cwd"))
}

/// The folder to start in for the window in front.
pub fn folder(root: &Root, exec: &dyn Exec, home: &Path) -> PathBuf {
    let found = exec
        .output("hyprctl", &["activewindow", "-j"])
        .ok()
        .and_then(|j| parse_window(&j))
        .and_then(|w| {
            if w.class == FILES_CLASS {
                // --auto-start=no: asking never starts Files.
                let j = exec
                    .output(
                        "busctl",
                        &[
                            "--user",
                            "--json=short",
                            "--auto-start=no",
                            "get-property",
                            "org.freedesktop.FileManager1",
                            "/org/freedesktop/FileManager1",
                            "org.freedesktop.FileManager1",
                            "OpenWindowsWithLocations",
                        ],
                    )
                    .ok()?;
                files_folder(&parse_files_windows(&j), &w.title)
            } else if w.pid > 0 {
                shell_folder(root, w.pid)
            } else {
                None
            }
        });
    match found {
        Some(p) if root.at(&p.to_string_lossy()).is_dir() => p,
        _ => home.to_owned(),
    }
}

/// `simurvan here [--show] -- <program> [args...]`.
pub fn run(show: bool, program: &[String]) -> ExitCode {
    let Some((name, args)) = program.split_first() else {
        eprintln!("error: say what to start: simurvan here -- foot");
        return ExitCode::from(EXIT_USAGE);
    };
    let home = std::env::var_os("HOME").map_or_else(|| PathBuf::from("/"), PathBuf::from);
    let dir = folder(
        &Root(PathBuf::from("/")),
        &simurvan_system::Bounded(ASK_LIMIT),
        &home,
    );
    let mut cmd = Command::new(name);
    cmd.args(args).current_dir(&dir);
    if show {
        cmd.arg(&dir);
    }
    let e = cmd.exec();
    eprintln!("error: could not start {name}: {e}");
    ExitCode::from(crate::EXIT_FAILED)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use simurvan_system::Error;
    use std::cell::RefCell;
    use std::os::unix::fs::symlink;

    struct Answers(RefCell<Vec<(&'static str, Result<String, ()>)>>);
    impl Exec for Answers {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
            let mut w = self.0.borrow_mut();
            let (want, r) = w.remove(0);
            assert!(
                want == program && (program != "busctl" || args.contains(&"--auto-start=no")),
                "expected {want}, got {program} {args:?}"
            );
            r.map_err(|()| Error::Invalid("no".into()))
        }
        fn live(&self, _: &str, _: &[&str]) -> Result<i32, Error> {
            Err(Error::Invalid("not used".into()))
        }
    }

    fn proc_shell(
        root: &Path,
        term: u32,
        shell: u32,
        session: u32,
        tty: i64,
        exe: &str,
        cwd: &Path,
    ) {
        let task = root.join(format!("proc/{term}/task/{term}"));
        std::fs::create_dir_all(&task).expect("task");
        std::fs::write(task.join("children"), format!("{} {shell} ", shell - 5)).expect("children");
        let p = root.join(format!("proc/{shell}"));
        std::fs::create_dir_all(&p).expect("proc");
        std::fs::write(
            p.join("stat"),
            format!("{shell} (ba sh) S {term} {shell} {session} {tty} 0 0"),
        )
        .expect("stat");
        symlink(exe, p.join("exe")).expect("exe");
        symlink(cwd, p.join("cwd")).expect("cwd");
        std::fs::create_dir_all(root.join("etc")).expect("etc");
        std::fs::write(
            root.join("etc/shells"),
            "# shells\n/bin/bash\n/usr/bin/bash\n",
        )
        .expect("shells");
    }

    #[test]
    fn reads_the_window_in_front() {
        let w = parse_window(r#"{"class":"foot","title":"~","pid":4242}"#);
        assert_eq!(
            w,
            Some(Window {
                class: "foot".into(),
                title: "~".into(),
                pid: 4242
            })
        );
        assert_eq!(parse_window("{}"), None);
        assert_eq!(parse_window("Invalid"), None);
    }

    #[test]
    fn files_uris_become_folders_only_when_local() {
        assert_eq!(
            local_path("file:///home/a/My%20Files"),
            Some(PathBuf::from("/home/a/My Files"))
        );
        assert_eq!(
            local_path("file:///home/a/%D8%AF%D8%A7%D9%86%D9%84%D9%88%D8%AF"),
            Some(PathBuf::from("/home/a/دانلود"))
        );
        assert_eq!(local_path("sftp://10.0.0.2/root"), None);
        assert_eq!(local_path("trash:///"), None);
        assert_eq!(local_path("file://host/x"), None);
        assert_eq!(local_path("file:///home/a/%2"), None);
        assert_eq!(local_path("file:///home/a/%2E%2E/b"), None);
    }

    #[test]
    fn the_files_window_is_matched_by_its_title() {
        let j = r#"{"type":"a{sas}","data":{
            "/org/gnome/Nautilus/window/1":["file:///home/a"],
            "/org/gnome/Nautilus/window/3":["file:///home/a/Downloads"],
            "/org/gnome/Nautilus/window/2":["sftp://h/Downloads","file:///home/a/src"]}}"#;
        let w = parse_files_windows(j);
        assert_eq!(w.iter().map(|x| x.0).collect::<Vec<_>>(), vec![3, 2, 1]);
        assert_eq!(
            files_folder(&w, "Downloads"),
            Some(PathBuf::from("/home/a/Downloads"))
        );
        assert_eq!(files_folder(&w, "src"), Some(PathBuf::from("/home/a/src")));
        // Home has a translated title; with several windows, no guess.
        assert_eq!(files_folder(&w, "Home"), None);
        let one =
            parse_files_windows(r#"{"data":{"/org/gnome/Nautilus/window/7":["file:///home/a"]}}"#);
        assert_eq!(files_folder(&one, "Home"), Some(PathBuf::from("/home/a")));
        assert_eq!(parse_files_windows("not json"), Vec::new());
    }

    #[test]
    fn two_folders_with_one_name_go_to_the_newest_window() {
        let j = r#"{"data":{"/org/gnome/Nautilus/window/4":["file:///b/src"],
                            "/org/gnome/Nautilus/window/9":["file:///a/src"]}}"#;
        assert_eq!(
            files_folder(&parse_files_windows(j), "src"),
            Some(PathBuf::from("/a/src"))
        );
    }

    #[test]
    fn a_terminals_shell_gives_its_folder() {
        let t = tempfile::tempdir().expect("temp");
        let work = t.path().join("home/a/work");
        std::fs::create_dir_all(&work).expect("work");
        proc_shell(t.path(), 100, 120, 120, 34816, "/usr/bin/bash", &work);
        assert_eq!(shell_folder(&Root(t.path().into()), 100), Some(work));
    }

    #[test]
    fn a_child_that_is_not_a_terminal_shell_gives_nothing() {
        let t = tempfile::tempdir().expect("temp");
        let w = t.path().join("w");
        std::fs::create_dir_all(&w).expect("w");
        // Not leading its own session (a browser's helper).
        proc_shell(t.path(), 100, 120, 100, 34816, "/usr/bin/bash", &w);
        assert_eq!(shell_folder(&Root(t.path().into()), 100), None);
        // No terminal.
        let t = tempfile::tempdir().expect("temp");
        proc_shell(t.path(), 100, 120, 120, 0, "/usr/bin/bash", &w);
        assert_eq!(shell_folder(&Root(t.path().into()), 100), None);
        // Not a shell /etc/shells lists.
        let t = tempfile::tempdir().expect("temp");
        proc_shell(t.path(), 100, 120, 120, 34816, "/usr/bin/python3", &w);
        assert_eq!(shell_folder(&Root(t.path().into()), 100), None);
        assert_eq!(shell_folder(&Root(t.path().into()), 999), None);
    }

    #[test]
    fn the_folder_follows_the_window_in_front_or_is_home() {
        let t = tempfile::tempdir().expect("temp");
        let dl = t.path().join("home/a/Downloads");
        std::fs::create_dir_all(&dl).expect("dl");
        let root = Root(t.path().into());
        let home = Path::new("/home/a");
        let files = format!(
            r#"{{"data":{{"/org/gnome/Nautilus/window/1":["file://{}"]}}}}"#,
            "/home/a/Downloads"
        );
        let ex = Answers(RefCell::new(vec![
            (
                "hyprctl",
                Ok(r#"{"class":"org.gnome.Nautilus","title":"Downloads","pid":5}"#.into()),
            ),
            ("busctl", Ok(files)),
        ]));
        assert_eq!(folder(&root, &ex, home), PathBuf::from("/home/a/Downloads"));
        // A folder that is gone, Hyprland silent, or another app: home.
        let ex = Answers(RefCell::new(vec![
            (
                "hyprctl",
                Ok(r#"{"class":"org.gnome.Nautilus","title":"Gone","pid":5}"#.into()),
            ),
            (
                "busctl",
                Ok(r#"{"data":{"/org/gnome/Nautilus/window/1":["file:///gone/Gone"]}}"#.into()),
            ),
        ]));
        assert_eq!(folder(&root, &ex, home), home);
        let ex = Answers(RefCell::new(vec![("hyprctl", Err(()))]));
        assert_eq!(folder(&root, &ex, home), home);
        let ex = Answers(RefCell::new(vec![(
            "hyprctl",
            Ok(r#"{"class":"chromium","title":"x","pid":77}"#.into()),
        )]));
        assert_eq!(folder(&root, &ex, home), home);
    }
}
