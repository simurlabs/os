//! A theme change reaches the apps already running (ADR 0237), where an
//! app can be told:
//!
//! - `GSettings`: `color-scheme` (`prefer-dark` or `prefer-light`), which
//!   libadwaita reads through the settings portal and follows at once,
//!   and `gtk-theme` `Simurvan` for the GTK 3 apps. GTK 3 loads a theme
//!   again only when its name changes, so when the name is already
//!   Simurvan's it is set to the plain adw-gtk3 and back. A GTK theme the
//!   person chose is kept. Only for the account's own home (never a test's
//!   or a build's `HOME`), and only when the GTK files changed.
//! - btop: `SIGUSR2`, which makes it read its config and theme again; sent
//!   only to a btop of this account that catches it (one just starting
//!   would be ended by it).
//!
//! Every other app reads its file when it starts (fzf, bat, mpv, a GTK 4
//! app's exact colours) or when it is focused (lazygit).

use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

/// `GSettings`' schema for both keys.
pub(crate) const INTERFACE: &str = "org.gnome.desktop.interface";

/// The GTK 3 themes that are no one's choice: the defaults and the plain
/// adw-gtk3. Any other (`HighContrast`, a theme the person installed) is
/// theirs and kept.
pub(crate) const PLAIN_GTK3: [&str; 6] = [
    "",
    "Adwaita",
    "Adwaita-dark",
    "Default",
    "adw-gtk3",
    "adw-gtk3-dark",
];

/// Whether every path in `paths` is inside the home `passwd` gives the
/// account `euid`: `GSettings` belong to the account, so a theme applied
/// for another `HOME` (a test, a build) leaves them alone.
pub(crate) fn own_home(paths: &[&Path], passwd: &str, euid: u32) -> bool {
    let home = passwd.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        (f.len() >= 7 && f[2].parse::<u32>().ok() == Some(euid) && f[5].starts_with('/'))
            .then(|| PathBuf::from(f[5]))
    });
    let Some(home) = home.filter(|h| h != Path::new("/")) else {
        return false;
    };
    paths.iter().all(|p| p.starts_with(&home))
}

/// Why a `gsettings` call gave no answer.
#[derive(Debug, PartialEq, Eq)]
pub(crate) enum Failed {
    /// There is no `gsettings` (no GLib): nothing to tell.
    Missing,
    /// It ran and failed, with what it said.
    Said(String),
}

/// What [`gsettings`] did, to be said.
#[derive(Debug, Default, PartialEq, Eq)]
pub(crate) struct Told {
    /// What was set, or kept, in words.
    pub said: Vec<String>,
    /// What could not be set.
    pub warnings: Vec<String>,
}

/// Sets `color-scheme` to `scheme` (`default` where the schema is older
/// than `prefer-light`) and, unless the person chose a GTK theme of their
/// own, `gtk-theme` to `Simurvan`, through `run` (`gsettings` with these
/// arguments, its output). `gtk3_changed`: the GTK 3 theme's file was
/// written, so GTK 3 apps already in Simurvan's theme are made to read it
/// again (via `plain`, adw-gtk3 for the theme's variant). The way back
/// from `plain` goes through `back`, never refused for time spent before
/// it (review on #464): once `plain` is set, GTK 3 apps would stay in it.
pub(crate) fn gsettings(
    scheme: &str,
    plain: &str,
    gtk3_changed: bool,
    run: &dyn Fn(&[&str]) -> Result<String, Failed>,
    back: &dyn Fn(&[&str]) -> Result<String, Failed>,
) -> Told {
    let mut told = Told::default();
    match run(&["set", INTERFACE, "color-scheme", scheme]) {
        Ok(_) => told.said.push(format!("color-scheme {scheme}")),
        Err(Failed::Missing) => return told,
        Err(Failed::Said(why)) if scheme == "prefer-light" => {
            // GSettings' schemas before prefer-light: default is light.
            match run(&["set", INTERFACE, "color-scheme", "default"]) {
                Ok(_) => told.said.push("color-scheme default".to_owned()),
                Err(e) => told
                    .warnings
                    .push(format!("color-scheme was not set: {why}; {}", reason(&e))),
            }
        }
        Err(e) => told
            .warnings
            .push(format!("color-scheme was not set: {}", reason(&e))),
    }
    let current = match run(&["get", INTERFACE, "gtk-theme"]) {
        Ok(v) => v.trim().trim_matches('\'').to_owned(),
        Err(e) => {
            told.warnings
                .push(format!("gtk-theme was not read: {}", reason(&e)));
            return told;
        }
    };
    let set = |name: &str| run(&["set", INTERFACE, "gtk-theme", name]);
    let theme = simurvan_theme::apps::GTK3_THEME;
    if PLAIN_GTK3.contains(&current.as_str()) {
        match set(theme) {
            Ok(_) => told.said.push(format!("gtk-theme {theme}")),
            Err(e) => told
                .warnings
                .push(format!("gtk-theme was not set: {}", reason(&e))),
        }
    } else if current == theme {
        if gtk3_changed {
            // The same name loads nothing again: away and back.
            match set(plain).and_then(|_| back(&["set", INTERFACE, "gtk-theme", theme])) {
                Ok(_) => told
                    .said
                    .push(format!("gtk-theme {theme} (the GTK 3 apps read it again)")),
                Err(e) => told
                    .warnings
                    .push(format!("gtk-theme was not set again: {}", reason(&e))),
            }
        }
    } else if gtk3_changed {
        told.said.push(format!(
            "gtk-theme kept as you chose it ({current}); the GTK 3 apps follow the theme with gtk-theme {theme}"
        ));
    }
    told
}

fn reason(e: &Failed) -> String {
    match e {
        Failed::Missing => "there is no gsettings".to_owned(),
        Failed::Said(why) => why.clone(),
    }
}

/// `gsettings ARGS` for one apply: its output, or why there is none.
/// Bounded (ADR 0380, review on #464): `theme apply` runs it holding the
/// theme lock, so a `GSettings` that never answers (a dconf service that
/// hangs) must not hold every later theme change. Every call of the apply
/// shares one deadline, [`GSETTINGS_LIMIT`] from the first: a limit for
/// each call alone let three or four in a row hold the lock past
/// [`crate::theme_apply::LOCK_WAIT`].
pub(crate) fn run_gsettings() -> impl Fn(&[&str]) -> Result<String, Failed> {
    sharing(GSETTINGS_LIMIT, Instant::now, |args, left| {
        run_limited("gsettings", args, left)
    })
}

/// `gsettings ARGS` with a limit of its own, [`GSETTINGS_LIMIT`]: the
/// switch back from the plain GTK 3 theme, which must run even when the
/// apply's other calls used their time.
pub(crate) fn finish_gsettings(args: &[&str]) -> Result<String, Failed> {
    run_limited("gsettings", args, GSETTINGS_LIMIT)
}

/// How long `GSettings` may take in one apply, every call together; the
/// switch back ([`finish_gsettings`]) may take as long again.
pub(crate) const GSETTINGS_LIMIT: Duration = Duration::from_secs(5);

/// `run` with one deadline, `limit` from now by `now`, for every call:
/// each is given the time left, and once none is left it is not run.
fn sharing(
    limit: Duration,
    now: impl Fn() -> Instant,
    run: impl Fn(&[&str], Duration) -> Result<String, Failed>,
) -> impl Fn(&[&str]) -> Result<String, Failed> {
    let until = now() + limit;
    move |args| match until.checked_duration_since(now()) {
        Some(left) if !left.is_zero() => run(args, left),
        _ => Err(Failed::Said(format!(
            "not asked: GSettings had {} s in all and used them",
            limit.as_secs()
        ))),
    }
}

/// `program ARGS` under `timeout`, stopped after `limit` (a millisecond
/// at least: `timeout 0` would never stop it): its output, or why there
/// is none. A program that is not there is [`Failed::Missing`].
fn run_limited(program: &str, args: &[&str], limit: Duration) -> Result<String, Failed> {
    let ms = limit.as_millis().max(1);
    let secs = format!("{}.{:03}", ms / 1000, ms % 1000);
    let out = std::process::Command::new("/usr/bin/timeout")
        .args(["--kill-after=2", "--", secs.as_str(), program])
        .args(args)
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| Failed::Said(format!("timeout: {e}")))?;
    let err = String::from_utf8_lossy(&out.stderr).trim().to_owned();
    match out.status.code() {
        // `timeout`'s own codes: 127 the program is not there, 124 and
        // 137 the limit.
        Some(127) => return Err(Failed::Missing),
        Some(124 | 137) => {
            return Err(Failed::Said(format!(
                "{program} did not finish within {:.1} s and was stopped",
                limit.as_secs_f64()
            )));
        }
        _ => {}
    }
    // dconf that cannot reach its service warns and keeps the value in
    // memory only: not set.
    if out.status.success() && err.is_empty() {
        Ok(String::from_utf8_lossy(&out.stdout).into_owned())
    } else if err.is_empty() {
        Err(Failed::Said(format!("{program} ended with {}", out.status)))
    } else {
        Err(Failed::Said(
            err.lines().next().unwrap_or_default().to_owned(),
        ))
    }
}

/// `SIGUSR2`'s bit in a `/proc/PID/status` signal mask (signal 12).
const SIGUSR2_BIT: u64 = 1 << 11;

/// The btop processes in `proc` (a `/proc`) of the account `euid` that
/// catch `SIGUSR2`, by pid.
pub(crate) fn btops(proc: &Path, euid: u32) -> Vec<u32> {
    let Ok(rd) = std::fs::read_dir(proc) else {
        return Vec::new();
    };
    let mut out: Vec<u32> = rd
        .filter_map(Result::ok)
        .filter_map(|e| {
            let pid: u32 = e.file_name().to_str()?.parse().ok()?;
            let comm = std::fs::read_to_string(e.path().join("comm")).ok()?;
            if comm.trim_end_matches('\n') != "btop" {
                return None;
            }
            let status = std::fs::read_to_string(e.path().join("status")).ok()?;
            let field = |name: &str| {
                status
                    .lines()
                    .find_map(|l| l.strip_prefix(name))
                    .map(str::trim)
            };
            let uid: u32 = field("Uid:")?.split_whitespace().nth(1)?.parse().ok()?;
            let caught = u64::from_str_radix(field("SigCgt:")?, 16).ok()?;
            (uid == euid && caught & SIGUSR2_BIT != 0).then_some(pid)
        })
        .collect();
    out.sort_unstable();
    out
}

/// Tells each btop in `pids` to read its theme again (`kill -USR2`).
pub(crate) fn tell_btops(pids: &[u32]) -> Result<(), String> {
    if pids.is_empty() {
        return Ok(());
    }
    let out = std::process::Command::new("kill")
        .arg("-USR2")
        .args(pids.iter().map(u32::to_string))
        .stdin(std::process::Stdio::null())
        .output()
        .map_err(|e| e.to_string())?;
    if out.status.success() {
        Ok(())
    } else {
        Err(String::from_utf8_lossy(&out.stderr).trim().to_owned())
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::cell::RefCell;

    const PASSWD: &str = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000:Saman:/home/saman:/bin/bash\nsvc:x:990:990::/:/usr/bin/nologin\n";

    /// ADR 0380 (review on #464): a gsettings that hangs is stopped, so
    /// it never holds the theme lock; one that is not there is Missing.
    #[test]
    fn a_program_that_hangs_is_stopped() {
        assert!(matches!(
            // Never ends by itself, and needs nothing but coreutils.
            run_limited("tail", &["-f", "/dev/null"], Duration::from_secs(1)),
            Err(Failed::Said(why)) if why.contains("was stopped")
        ));
        assert!(matches!(
            run_limited("simurvan-no-such-program", &[], Duration::from_secs(1)),
            Err(Failed::Missing)
        ));
        assert!(
            matches!(run_limited("echo", &["hi"], Duration::from_secs(5)), Ok(s) if s == "hi\n")
        );
    }

    /// Review on #464: every `GSettings` call of one apply shares one
    /// deadline. A clock of its own (no waiting): a gsettings that hangs
    /// uses all the time it is given, so the first call takes the whole
    /// limit and none after it is run; calls that answer are each given
    /// what is left.
    #[test]
    fn gsettings_calls_share_one_deadline() {
        use std::cell::{Cell, RefCell};
        let limit = Duration::from_secs(5);
        let start = Instant::now();
        for hangs in [true, false] {
            let clock = Cell::new(start);
            let given = RefCell::new(Vec::<Duration>::new());
            let run = sharing(
                limit,
                || clock.get(),
                |_: &[&str], left: Duration| {
                    given.borrow_mut().push(left);
                    if hangs {
                        clock.set(clock.get() + left);
                        Err(Failed::Said("stopped".to_owned()))
                    } else {
                        clock.set(clock.get() + Duration::from_secs(1));
                        Ok("'Simurvan'\n".to_owned())
                    }
                },
            );
            let told = gsettings("prefer-light", "adw-gtk3", true, &run, &run);
            if hangs {
                assert_eq!(*given.borrow(), [limit]);
                assert_eq!(clock.get() - start, limit);
                assert!(
                    told.warnings.iter().all(|w| w.contains("not asked")),
                    "{told:?}"
                );
            } else {
                let s = Duration::from_secs;
                assert_eq!(*given.borrow(), [s(5), s(4), s(3), s(2)]);
                assert!(told.warnings.is_empty(), "{told:?}");
            }
        }
    }

    /// Review on #464 (Greptile): when the switch to the plain GTK 3
    /// theme uses the last of the deadline, the switch back to Simurvan's
    /// still runs, so GTK 3 apps are never left in the plain theme.
    #[test]
    fn the_switch_back_runs_after_the_deadline() {
        use std::cell::{Cell, RefCell};
        let limit = Duration::from_secs(5);
        let start = Instant::now();
        let clock = Cell::new(start);
        let asked = RefCell::new(Vec::<String>::new());
        let run = sharing(
            limit,
            || clock.get(),
            |a: &[&str], left: Duration| {
                asked.borrow_mut().push(a.join(" "));
                // Setting the plain theme uses all the time left.
                if a.last() == Some(&"adw-gtk3") {
                    clock.set(clock.get() + left);
                }
                Ok("'Simurvan'\n".to_owned())
            },
        );
        let back = |a: &[&str]| {
            asked.borrow_mut().push(format!("back: {}", a.join(" ")));
            Ok(String::new())
        };
        let told = gsettings("prefer-dark", "adw-gtk3", true, &run, &back);
        assert!(told.warnings.is_empty(), "{told:?}");
        assert_eq!(
            asked.borrow().last().map(String::as_str),
            Some("back: set org.gnome.desktop.interface gtk-theme Simurvan")
        );
    }

    #[test]
    fn only_the_accounts_own_home_has_its_gsettings_set() {
        let c = Path::new("/home/saman/.config");
        let d = Path::new("/home/saman/.local/share");
        assert!(own_home(&[c, d], PASSWD, 1000));
        assert!(!own_home(&[c, Path::new("/tmp/x/share")], PASSWD, 1000));
        assert!(!own_home(&[Path::new("/tmp/t/.config")], PASSWD, 1000));
        assert!(!own_home(&[c], PASSWD, 1001));
        assert!(own_home(&[Path::new("/root/.config")], PASSWD, 0));
        // An account whose home is / owns no config.
        assert!(!own_home(&[Path::new("/x/.config")], PASSWD, 990));
        // /home/samanx is not inside /home/saman.
        assert!(!own_home(
            &[Path::new("/home/samanx/.config")],
            PASSWD,
            1000
        ));
    }

    /// A stand-in for gsettings: the calls, and the values it holds.
    struct Fake {
        calls: RefCell<Vec<String>>,
        theme: RefCell<String>,
        no_prefer_light: bool,
        missing: bool,
    }

    impl Fake {
        fn new(theme: &str) -> Self {
            Self {
                calls: RefCell::new(Vec::new()),
                theme: RefCell::new(theme.to_owned()),
                no_prefer_light: false,
                missing: false,
            }
        }
        fn run(&self, args: &[&str]) -> Result<String, Failed> {
            if self.missing {
                return Err(Failed::Missing);
            }
            self.calls.borrow_mut().push(args.join(" "));
            match args {
                ["set", _, "color-scheme", "prefer-light"] if self.no_prefer_light => {
                    Err(Failed::Said("not a valid value".into()))
                }
                ["get", _, "gtk-theme"] => Ok(format!("'{}'\n", self.theme.borrow())),
                ["set", _, "gtk-theme", v] => {
                    *self.theme.borrow_mut() = (*v).to_owned();
                    Ok(String::new())
                }
                _ => Ok(String::new()),
            }
        }
        fn calls(&self) -> Vec<String> {
            self.calls.borrow().clone()
        }
    }

    const I: &str = INTERFACE;

    #[test]
    fn a_plain_gtk_theme_becomes_simurvans_and_the_scheme_is_set() {
        let f = Fake::new("Adwaita");
        let t = gsettings("prefer-dark", "adw-gtk3-dark", true, &|a| f.run(a), &|a| {
            f.run(a)
        });
        assert_eq!(
            f.calls(),
            vec![
                format!("set {I} color-scheme prefer-dark"),
                format!("get {I} gtk-theme"),
                format!("set {I} gtk-theme Simurvan"),
            ]
        );
        assert!(t.warnings.is_empty(), "{t:?}");
        assert_eq!(*f.theme.borrow(), "Simurvan");
    }

    #[test]
    fn simurvans_theme_is_set_away_and_back_when_its_file_changed() {
        let f = Fake::new("Simurvan");
        gsettings("prefer-light", "adw-gtk3", true, &|a| f.run(a), &|a| {
            f.run(a)
        });
        assert_eq!(
            f.calls()[2..],
            [
                format!("set {I} gtk-theme adw-gtk3"),
                format!("set {I} gtk-theme Simurvan")
            ]
        );
        // Its file unchanged: nothing to read again.
        let f = Fake::new("Simurvan");
        gsettings("prefer-light", "adw-gtk3", false, &|a| f.run(a), &|a| {
            f.run(a)
        });
        assert_eq!(f.calls().len(), 2);
    }

    #[test]
    fn a_gtk_theme_the_person_chose_is_kept_and_said() {
        let f = Fake::new("HighContrast");
        let t = gsettings("prefer-dark", "adw-gtk3-dark", true, &|a| f.run(a), &|a| {
            f.run(a)
        });
        assert_eq!(f.calls().len(), 2);
        assert_eq!(*f.theme.borrow(), "HighContrast");
        assert!(
            t.said
                .iter()
                .any(|s| s.contains("kept as you chose it (HighContrast)"))
        );
    }

    #[test]
    fn an_older_schema_takes_default_for_light() {
        let mut f = Fake::new("Adwaita");
        f.no_prefer_light = true;
        let t = gsettings("prefer-light", "adw-gtk3", false, &|a| f.run(a), &|a| {
            f.run(a)
        });
        assert_eq!(f.calls()[1], format!("set {I} color-scheme default"));
        assert!(t.warnings.is_empty(), "{t:?}");
    }

    #[test]
    fn without_gsettings_nothing_is_said() {
        let mut f = Fake::new("Adwaita");
        f.missing = true;
        assert_eq!(
            gsettings("prefer-dark", "adw-gtk3-dark", true, &|a| f.run(a), &|a| f
                .run(a)),
            Told::default()
        );
    }

    fn process(proc: &Path, pid: u32, comm: &str, uid: u32, caught: &str) {
        let d = proc.join(pid.to_string());
        std::fs::create_dir_all(&d).unwrap();
        std::fs::write(d.join("comm"), format!("{comm}\n")).unwrap();
        std::fs::write(
            d.join("status"),
            format!("Name:\t{comm}\nUid:\t{uid}\t{uid}\t{uid}\t{uid}\nSigCgt:\t{caught}\n"),
        )
        .unwrap();
    }

    #[test]
    fn only_this_accounts_btops_that_catch_sigusr2_are_told() {
        let d = tempfile::tempdir().unwrap();
        let p = d.path();
        process(p, 40, "btop", 1000, "0000000000004a03"); // catches 12
        process(p, 41, "btop", 1000, "0000000000000003"); // just starting
        process(p, 42, "btop", 1001, "0000000000004a03"); // someone else's
        process(p, 43, "bash", 1000, "0000000000004a03");
        process(p, 7, "btop", 1000, "0000000000000800");
        std::fs::create_dir_all(p.join("self")).unwrap();
        assert_eq!(btops(p, 1000), vec![7, 40]);
        assert_eq!(btops(&p.join("missing"), 1000), Vec::<u32>::new());
        assert_eq!(tell_btops(&[]), Ok(()));
    }
}
