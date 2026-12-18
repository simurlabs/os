//! The New project panel's facts (ADR 0230): the git folders in a home,
//! most recently changed first, and what one folder is. Read from the
//! files git keeps (HEAD, logs/HEAD, index) with no git process, the walk
//! bounded in depth, folders and time, so the panel opens at once on any
//! home. Nothing here writes.

use serde::Serialize;
use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Duration, Instant, SystemTime};

/// How far the walk for git folders goes.
#[derive(Debug, Clone, Copy)]
pub struct Limits {
    /// Folders below home: 1 is home's own folders.
    pub depth: usize,
    /// Folders read at most.
    pub folders: usize,
    /// Time at most.
    pub time: Duration,
    /// Git folders kept, the newest.
    pub keep: usize,
}

impl Limits {
    /// The panel's: three deep, 4000 folders, 400 ms, 60 kept.
    pub const PANEL: Self = Self {
        depth: 3,
        folders: 4000,
        time: Duration::from_millis(400),
        keep: 60,
    };
}

/// A folder as the panel shows it: only what the machine says.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Facts {
    pub path: String,
    /// It is a folder.
    pub folder: bool,
    /// It holds a git repository (`.git`, a folder or a worktree's file).
    pub git: bool,
    /// The branch checked out, or the commit's first 7 hex when detached.
    pub branch: Option<String>,
    /// When git last recorded a change (logs/HEAD or index), Unix seconds.
    pub changed: Option<u64>,
    /// The project this folder already is, by name.
    pub project: Option<String>,
}

/// Where a folder's git data is: `.git` itself, or the folder a
/// worktree's `.git` file names (`gitdir: ...`).
fn git_dir(folder: &Path) -> Option<PathBuf> {
    let dot = folder.join(".git");
    let meta = std::fs::symlink_metadata(&dot).ok()?;
    if meta.is_dir() {
        return Some(dot);
    }
    let text = std::fs::read_to_string(&dot).ok()?;
    let to = text.lines().next()?.strip_prefix("gitdir:")?.trim();
    let to = Path::new(to);
    let to = if to.is_absolute() {
        to.to_path_buf()
    } else {
        folder.join(to)
    };
    to.is_dir().then_some(to)
}

/// The branch HEAD names: `ref: refs/heads/main` is `main`; a detached
/// HEAD is its commit's first 7 hex.
pub fn branch_of(head: &str) -> Option<String> {
    let head = head.trim();
    if let Some(r) = head.strip_prefix("ref:") {
        let r = r.trim();
        let b = r.strip_prefix("refs/heads/").unwrap_or(r);
        return (!b.is_empty()).then(|| b.to_owned());
    }
    (head.len() >= 7 && head.chars().all(|c| c.is_ascii_hexdigit())).then(|| head[..7].to_owned())
}

fn mtime(p: &Path) -> Option<u64> {
    std::fs::metadata(p)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
        .map(|d| d.as_secs())
}

/// What `path` is. `projects` are (name, folder) pairs, folders expanded.
pub fn about(path: &Path, projects: &[(String, PathBuf)]) -> Facts {
    let folder = path.is_dir();
    let gd = if folder { git_dir(path) } else { None };
    let branch = gd
        .as_deref()
        .and_then(|g| std::fs::read_to_string(g.join("HEAD")).ok())
        .and_then(|h| branch_of(&h));
    let changed = gd.as_deref().and_then(|g| {
        [g.join("logs").join("HEAD"), g.join("index"), g.join("HEAD")]
            .iter()
            .filter_map(|p| mtime(p))
            .max()
    });
    Facts {
        path: path.to_string_lossy().into_owned(),
        folder,
        git: gd.is_some(),
        branch,
        changed,
        project: project_at(path, projects),
    }
}

fn same(a: &Path, b: &Path) -> bool {
    let trim = |p: &Path| p.components().collect::<PathBuf>();
    if trim(a) == trim(b) {
        return true;
    }
    matches!((a.canonicalize(), b.canonicalize()), (Ok(x), Ok(y)) if x == y)
}

fn project_at(path: &Path, projects: &[(String, PathBuf)]) -> Option<String> {
    projects
        .iter()
        .find(|(_, p)| same(p, path))
        .map(|(n, _)| n.clone())
}

/// The git folders under `home`, newest change first (then by path), as
/// far as `limits` let the walk go: hidden folders, symlinks and
/// `node_modules` are not entered, nor is a git folder's inside.
pub fn suggest(home: &Path, projects: &[(String, PathBuf)], limits: Limits) -> Vec<Facts> {
    let start = Instant::now();
    let mut read = 0usize;
    let mut found = Vec::new();
    let mut level = vec![home.to_path_buf()];
    'walk: for _ in 0..limits.depth {
        let mut next = Vec::new();
        for dir in level {
            if read >= limits.folders || start.elapsed() >= limits.time {
                break 'walk;
            }
            read += 1;
            let Ok(entries) = std::fs::read_dir(&dir) else {
                continue;
            };
            let mut kids: Vec<PathBuf> = entries
                .filter_map(Result::ok)
                .filter(|e| e.file_type().is_ok_and(|t| t.is_dir()))
                .filter(|e| {
                    let n = e.file_name();
                    let n = n.to_string_lossy();
                    !n.starts_with('.') && n != "node_modules"
                })
                .map(|e| e.path())
                .collect();
            kids.sort();
            for k in kids {
                if git_dir(&k).is_some() {
                    found.push(about(&k, projects));
                } else {
                    next.push(k);
                }
            }
        }
        level = next;
    }
    found.sort_by(|a, b| b.changed.cmp(&a.changed).then_with(|| a.path.cmp(&b.path)));
    found.truncate(limits.keep);
    found
}

/// The folders a typed path can go on to, for Tab: inside it when it ends
/// in `/`, else beside it starting with what was typed; hidden ones only
/// when a `.` was typed. Full paths ending in `/`, sorted, at most 50.
pub fn next_folders(typed: &str) -> Vec<String> {
    let (parent, prefix) = match typed.rfind('/') {
        Some(i) => (&typed[..=i], &typed[i + 1..]),
        None => return Vec::new(),
    };
    let Ok(entries) = std::fs::read_dir(parent) else {
        return Vec::new();
    };
    let mut out: Vec<String> = entries
        .filter_map(Result::ok)
        .filter(|e| e.path().is_dir())
        .filter_map(|e| e.file_name().into_string().ok())
        .filter(|n| n.starts_with(prefix) && (prefix.starts_with('.') || !n.starts_with('.')))
        .map(|n| format!("{parent}{n}/"))
        .collect();
    out.sort();
    out.truncate(50);
    out
}

/// The projects of system.toml at `file` as (name, folder), `~/` expanded;
/// none when there is no file or it does not load.
fn projects_of(file: Option<PathBuf>, home: Option<&Path>) -> Vec<(String, PathBuf)> {
    let Some(f) = file.or_else(simurvan_config::default_path) else {
        return Vec::new();
    };
    simurvan_config::load(&f).map_or_else(
        |_| Vec::new(),
        |l| {
            l.config
                .projects
                .into_iter()
                .map(|p| (p.name, simurvan_config::expand_home(&p.path, home)))
                .collect()
        },
    )
}

fn print<T: Serialize>(v: &T) -> ExitCode {
    match serde_json::to_string(v) {
        Ok(s) => crate::emit(&format!("{s}\n")).map_or_else(|c| c, |()| ExitCode::SUCCESS),
        Err(e) => {
            eprintln!("error: {e}");
            ExitCode::from(crate::EXIT_FAILED)
        }
    }
}

/// `simurvan project suggest`: the git folders in home, as JSON.
pub fn suggest_cmd(home: Option<PathBuf>, file: Option<PathBuf>) -> ExitCode {
    let home = home.or_else(|| std::env::var_os("HOME").map(PathBuf::from));
    let Some(home) = home.filter(|h| h.is_absolute()) else {
        return print(&Vec::<Facts>::new());
    };
    let projects = projects_of(file, Some(&home));
    print(&suggest(&home, &projects, Limits::PANEL))
}

#[derive(Serialize)]
struct FactsOut {
    #[serde(flatten)]
    folder: Facts,
    next: Vec<String>,
}

/// `simurvan project folder PATH`: what PATH is and where Tab goes, as JSON.
pub fn folder_cmd(path: &Path, file: Option<PathBuf>) -> ExitCode {
    let home = std::env::var_os("HOME").map(PathBuf::from);
    let projects = projects_of(file, home.as_deref());
    print(&FactsOut {
        folder: about(path, &projects),
        next: next_folders(&path.to_string_lossy()),
    })
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::fs;

    fn repo(at: &Path, head: &str, changed: u64) {
        fs::create_dir_all(at.join(".git/logs")).unwrap();
        fs::write(at.join(".git/HEAD"), head).unwrap();
        fs::write(at.join(".git/logs/HEAD"), "").unwrap();
        let t = SystemTime::UNIX_EPOCH + Duration::from_secs(changed);
        for f in [".git/HEAD", ".git/logs/HEAD"] {
            fs::File::options()
                .write(true)
                .open(at.join(f))
                .unwrap()
                .set_modified(t)
                .unwrap();
        }
    }

    #[test]
    fn head_names_the_branch_or_the_detached_commit() {
        assert_eq!(branch_of("ref: refs/heads/main\n").as_deref(), Some("main"));
        assert_eq!(
            branch_of("ref: refs/heads/feat/wifi-panel\n").as_deref(),
            Some("feat/wifi-panel")
        );
        assert_eq!(
            branch_of("881e4cc2a7d0e9f1b2c3d4e5f60718293a4b5c6d\n").as_deref(),
            Some("881e4cc")
        );
        assert_eq!(branch_of(""), None);
        assert_eq!(branch_of("ref: "), None);
        assert_eq!(branch_of("not a head"), None);
    }

    #[test]
    fn git_folders_come_newest_first_and_known_ones_are_named() {
        let h = tempfile::tempdir().unwrap();
        let home = h.path();
        repo(&home.join("code/old"), "ref: refs/heads/main\n", 1_000);
        repo(&home.join("code/new"), "ref: refs/heads/dev\n", 9_000);
        repo(&home.join("web"), "ref: refs/heads/main\n", 5_000);
        fs::create_dir_all(home.join("music/albums")).unwrap();
        let projects = vec![("site".to_owned(), home.join("web"))];
        let got = suggest(home, &projects, Limits::PANEL);
        let names: Vec<&str> = got
            .iter()
            .map(|f| f.path.rsplit('/').next().unwrap())
            .collect();
        assert_eq!(names, ["new", "web", "old"]);
        assert_eq!(got[0].branch.as_deref(), Some("dev"));
        assert_eq!(got[0].changed, Some(9_000));
        assert!(got[0].git && got[0].folder);
        assert_eq!(got[1].project.as_deref(), Some("site"));
        assert_eq!(got[0].project, None);
    }

    #[test]
    fn the_walk_is_bounded_and_skips_hidden_and_repo_insides() {
        let h = tempfile::tempdir().unwrap();
        let home = h.path();
        repo(&home.join("a/b/c"), "ref: refs/heads/main\n", 1);
        repo(&home.join("a/b/c/d/e"), "ref: refs/heads/main\n", 2);
        repo(&home.join("a/b/c2/deep"), "ref: refs/heads/main\n", 3);
        repo(&home.join(".cache/x"), "ref: refs/heads/main\n", 4);
        repo(&home.join("node_modules/y"), "ref: refs/heads/main\n", 5);
        let got = suggest(home, &[], Limits::PANEL);
        let paths: Vec<String> = got.iter().map(|f| f.path.clone()).collect();
        assert_eq!(paths, [home.join("a/b/c").to_string_lossy().into_owned()]);
        // A walk allowed one folder reads home alone; none in time, none.
        repo(&home.join("top"), "ref: refs/heads/main\n", 6);
        let one = Limits {
            folders: 1,
            ..Limits::PANEL
        };
        assert_eq!(suggest(home, &[], one).len(), 1);
        let none = Limits {
            time: Duration::ZERO,
            ..Limits::PANEL
        };
        assert_eq!(suggest(home, &[], none).len(), 0);
        let keep = Limits {
            keep: 1,
            ..Limits::PANEL
        };
        assert_eq!(suggest(home, &[], keep).len(), 1);
    }

    #[test]
    fn a_worktree_s_git_file_is_followed() {
        let h = tempfile::tempdir().unwrap();
        let wt = h.path().join("wt");
        fs::create_dir_all(h.path().join("main/.git/worktrees/wt")).unwrap();
        fs::write(
            h.path().join("main/.git/worktrees/wt/HEAD"),
            "ref: refs/heads/feat\n",
        )
        .unwrap();
        fs::create_dir_all(&wt).unwrap();
        fs::write(
            wt.join(".git"),
            format!(
                "gitdir: {}\n",
                h.path().join("main/.git/worktrees/wt").display()
            ),
        )
        .unwrap();
        let f = about(&wt, &[]);
        assert!(f.git);
        assert_eq!(f.branch.as_deref(), Some("feat"));
    }

    #[test]
    fn a_plain_folder_and_a_missing_one_say_so() {
        let h = tempfile::tempdir().unwrap();
        let plain = about(h.path(), &[]);
        assert!(plain.folder && !plain.git);
        assert_eq!(plain.branch, None);
        assert_eq!(plain.changed, None);
        let gone = about(&h.path().join("nope"), &[]);
        assert!(!gone.folder && !gone.git);
    }

    #[test]
    fn a_project_s_folder_is_known_with_or_without_a_trailing_slash() {
        let h = tempfile::tempdir().unwrap();
        let projects = vec![("app".to_owned(), h.path().to_path_buf())];
        let with_slash = PathBuf::from(format!("{}/", h.path().display()));
        assert_eq!(
            about(&with_slash, &projects).project.as_deref(),
            Some("app")
        );
    }

    #[test]
    fn tab_goes_on_inside_or_beside_what_was_typed() {
        let h = tempfile::tempdir().unwrap();
        for d in ["code", "codex", "docs", ".config"] {
            fs::create_dir_all(h.path().join(d)).unwrap();
        }
        fs::write(h.path().join("code.txt"), "").unwrap();
        let base = h.path().to_string_lossy().into_owned();
        assert_eq!(
            next_folders(&format!("{base}/co")),
            [format!("{base}/code/"), format!("{base}/codex/")]
        );
        assert_eq!(
            next_folders(&format!("{base}/")),
            [
                format!("{base}/code/"),
                format!("{base}/codex/"),
                format!("{base}/docs/")
            ]
        );
        assert_eq!(
            next_folders(&format!("{base}/.c")),
            [format!("{base}/.config/")]
        );
        assert_eq!(next_folders("relative").len(), 0);
        assert_eq!(next_folders(&format!("{base}/nope/x")).len(), 0);
    }
}
