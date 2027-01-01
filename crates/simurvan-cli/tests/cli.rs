#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use std::process::{Command, Output};

fn simurvan(args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(args)
        .output()
        .expect("run simurvan")
}

fn code(o: &Output) -> i32 {
    o.status.code().expect("exit code")
}

/// Under sudo (HOME is root's), `config path` and `config check` name the
/// invoking person's system.toml, as `simurvan doctor` does; `config init`
/// keeps HOME's, so it never leaves a root-owned file in their home.
#[test]
fn under_sudo_config_path_and_check_follow_the_invoking_user() {
    let passwd = std::fs::read_to_string("/etc/passwd").expect("passwd");
    // Any account other than root with an absolute home: only its path is
    // printed, nothing is read from or written to it.
    let (user, home) = passwd
        .lines()
        .find_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() >= 7 && f[0] != "root" && f[5].starts_with('/'))
                .then(|| (f[0].to_owned(), f[5].to_owned()))
        })
        .expect("an account besides root");
    let theirs = std::path::Path::new(&home).join(".config/simurvan/system.toml");
    let t = tempfile::tempdir().expect("tmp");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .env("HOME", t.path())
            .env_remove("XDG_CONFIG_HOME")
            .env("SUDO_USER", &user)
            .output()
            .expect("run simurvan")
    };
    let o = run(&["config", "path"]);
    assert_eq!(code(&o), 0, "{o:?}");
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        format!("{}\n", theirs.display())
    );
    let o = run(&["config", "check"]);
    assert!(
        String::from_utf8_lossy(&o.stderr).contains(&theirs.display().to_string())
            || String::from_utf8_lossy(&o.stdout).contains(&theirs.display().to_string()),
        "{o:?}"
    );
    let o = run(&["config", "init"]);
    assert_eq!(code(&o), 0, "{o:?}");
    assert!(t.path().join(".config/simurvan/system.toml").is_file());
}

#[test]
fn init_then_check_succeeds() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("nested/dir/system.toml");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&simurvan(&["config", "init", "--file", fs])), 0);
    assert_eq!(code(&simurvan(&["config", "check", "--file", fs])), 0);
}

/// Audit RX-CL-2: the file `config init` writes (every first login's)
/// names no project: the Project Rail shows only what the person adds.
#[test]
fn the_file_init_writes_names_no_project() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&simurvan(&["config", "init", "--file", fs])), 0);
    let o = simurvan(&["project", "list", "--file", fs]);
    assert_eq!(code(&o), 0, "{o:?}");
    assert_eq!(String::from_utf8_lossy(&o.stdout).trim(), "[]");
}

#[test]
fn init_never_overwrites_without_force() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "mine").expect("write");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&simurvan(&["config", "init", "--file", fs])), 1);
    assert_eq!(std::fs::read_to_string(&f).expect("read"), "mine");
}

#[test]
fn init_force_keeps_a_backup() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "mine").expect("write");
    let fs = f.to_str().expect("utf8");
    assert_eq!(
        code(&simurvan(&["config", "init", "--file", fs, "--force"])),
        0
    );
    let bak = t.path().join("system.toml.bak");
    assert_eq!(std::fs::read_to_string(bak).expect("bak"), "mine");
    // No temp files are left behind.
    let leftovers: Vec<_> = std::fs::read_dir(t.path())
        .expect("ls")
        .filter_map(Result::ok)
        .filter(|e| e.file_name().to_string_lossy().contains(".tmp-"))
        .collect();
    assert_eq!(leftovers.len(), 0);
}

#[test]
fn check_reports_errors_with_exit_1() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    std::fs::write(&f, "schema_version = 1\n[appearance]\nfont_size = 99\n").expect("write");
    let o = simurvan(&["config", "check", "--file", f.to_str().expect("utf8")]);
    assert_eq!(code(&o), 1);
    assert!(String::from_utf8_lossy(&o.stdout).contains("appearance.font_size"));
}

#[test]
fn check_missing_file_is_io_error() {
    let o = simurvan(&["config", "check", "--file", "/nonexistent/system.toml"]);
    assert_eq!(code(&o), 3);
}

/// Audit UI-6, ADR 0135: `config get` is what the session and the login
/// screen read `appearance.reduced_motion` with: the default without a
/// file, the file's value, nothing from a file that is not valid.
#[test]
fn config_get_prints_one_value_or_its_default() {
    let t = tempfile::tempdir().expect("tmp");
    let get = |f: &std::path::Path, key: &str| {
        let o = simurvan(&["config", "get", "--file", f.to_str().expect("utf8"), key]);
        (code(&o), String::from_utf8_lossy(&o.stdout).into_owned())
    };
    let none = t.path().join("none.toml");
    assert_eq!(
        get(&none, "appearance.reduced_motion"),
        (0, "false\n".into())
    );
    assert_eq!(get(&none, "appearance.theme"), (0, "sunset\n".into()));
    let f = t.path().join("system.toml");
    std::fs::write(
        &f,
        "schema_version = 1\n[appearance]\ntheme = \"lapis\"\nreduced_motion = true\n",
    )
    .expect("write");
    assert_eq!(get(&f, "appearance.reduced_motion"), (0, "true\n".into()));
    assert_eq!(get(&f, "appearance.theme"), (0, "lapis\n".into()));
    assert_eq!(get(&f, "update.keep_snapshots"), (0, "10\n".into()));
    assert_eq!(get(&f, "system.keyboard_layouts"), (0, "[\"us\"]\n".into()));
    assert_eq!(get(&f, "system.timezone"), (0, "\n".into()));
    assert_eq!(get(&f, "appearance.reduced_moton"), (2, String::new()));
    std::fs::write(
        &f,
        "schema_version = 1\n[appearance]\nreduced_motion = true\nfont_size = 99\n",
    )
    .expect("write");
    assert_eq!(get(&f, "appearance.reduced_motion"), (1, String::new()));
    std::fs::write(
        &f,
        "schema_version = 1\n[appearance]\nreduced_motion = \"yes\"\n",
    )
    .expect("write");
    assert_eq!(get(&f, "appearance.reduced_motion"), (1, String::new()));
    assert_eq!(
        get(t.path(), "appearance.reduced_motion"),
        (3, String::new())
    );
}

#[test]
fn usage_error_is_exit_2() {
    assert_eq!(code(&simurvan(&["no-such-command"])), 2);
}

#[test]
fn doctor_runs_and_never_panics() {
    let o = simurvan(&["doctor"]);
    assert!(matches!(code(&o), 0 | 1));
    assert!(String::from_utf8_lossy(&o.stdout).contains("root-fs"));
}

#[test]
fn doctor_keeps_its_status_when_the_reader_stops_early() {
    // `simurvan doctor | grep -q …` under pipefail: grep exits at its first
    // match and closes the pipe. Doctor used to panic on the next line
    // (exit 101), which failed the dual-boot E2E at random (run 46943079134).
    let (reader, writer) = std::io::pipe().expect("pipe");
    drop(reader);
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .arg("doctor")
        .stdout(writer)
        .output()
        .expect("run simurvan");
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(!err.contains("panicked"), "{err}");
    assert!(matches!(code(&o), 0 | 1), "{:?} {err}", o.status);
}

#[test]
fn theme_check_passes_for_builtins() {
    assert_eq!(code(&simurvan(&["theme", "check"])), 0);
}

#[test]
fn theme_render_writes_atomically_without_backup() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("hypr/simurvan-theme.lua");
    let fs = f.to_str().expect("utf8");
    let o = simurvan(&[
        "theme",
        "render",
        "hyprland",
        "--theme",
        "porcelain",
        "--output",
        fs,
    ]);
    assert_eq!(code(&o), 0);
    let text = std::fs::read_to_string(&f).expect("read");
    // ADR 0074: the compositor's night under every theme.
    assert!(text.contains("background_color = \"rgb(1A1D24)\""));
    assert_eq!(
        code(&simurvan(&["theme", "render", "hyprland", "--output", fs])),
        0
    );
    assert!(!t.path().join("hypr/simurvan-theme.lua.bak").exists());
}

/// The subcommands clap lists under `Commands:` in `args --help`, without
/// `help`.
fn listed_commands(args: &[&str]) -> Vec<String> {
    let mut a = args.to_vec();
    a.push("--help");
    let o = simurvan(&a);
    assert_eq!(code(&o), 0);
    String::from_utf8_lossy(&o.stdout)
        .lines()
        .skip_while(|l| !l.starts_with("Commands:"))
        .skip(1)
        .take_while(|l| l.starts_with("  "))
        .filter_map(|l| l.split_whitespace().next().map(str::to_owned))
        .filter(|c| c != "help")
        .collect()
}

/// Audit RX-CL-12: docs/CLI.md, the stable interface, had drifted from the
/// commands. Every visible command, and every subcommand of the groups
/// whose rows name each one, has a row; a command that does not exist has
/// none.
#[test]
fn every_visible_command_has_a_row_in_cli_md() {
    let doc = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../docs/CLI.md"))
        .expect("docs/CLI.md");
    let commands = listed_commands(&[]);
    assert!(commands.iter().any(|c| c == "doctor"), "{commands:?}");
    for c in &commands {
        assert!(
            doc.contains(&format!("`simurvan {c}")),
            "no row for `simurvan {c}`"
        );
    }
    for group in [
        "config", "theme", "project", "hardware", "machine", "monitors", "apps",
    ] {
        for sub in listed_commands(&[group]) {
            assert!(
                doc.contains(&format!("`simurvan {group} {sub}")),
                "no row for `simurvan {group} {sub}`"
            );
        }
    }
    assert!(
        !doc.contains("`simurvan apply"),
        "a row for a command that does not exist"
    );
}

/// Audit RX-CL-12: `theme render --help` named four of the six apps it
/// renders for; it names every target the renderer has.
#[test]
fn theme_render_help_names_every_target() {
    let o = simurvan(&["theme", "render", "--help"]);
    assert_eq!(code(&o), 0);
    let help = String::from_utf8_lossy(&o.stdout);
    for t in simurvan_theme::render::Target::ALL {
        assert!(help.contains(t.name()), "{} missing from: {help}", t.name());
    }
}

#[test]
fn theme_render_rejects_unknown_names() {
    assert_eq!(code(&simurvan(&["theme", "render", "nope"])), 2);
    assert_eq!(
        code(&simurvan(&["theme", "render", "foot", "--theme", "nope"])),
        2
    );
    // `theme apply` with an unknown theme is a wrong argument too: exit 2
    // and nothing written, as docs/CLI.md now says (audit RX-CL-5).
    let t = tempfile::tempdir().expect("tmp");
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["theme", "apply", "--theme", "nope"])
        .env("HOME", t.path())
        .env("XDG_CONFIG_HOME", t.path().join(".config"))
        .env("XDG_STATE_HOME", t.path().join(".local/state"))
        .env_remove("SUDO_USER")
        .output()
        .expect("run");
    assert_eq!(code(&o), 2);
    assert_eq!(std::fs::read_dir(t.path()).expect("dir").count(), 0);
}

fn simurvan_env(args: &[&str], dir: &std::path::Path) -> Output {
    Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(args)
        .env("XDG_RUNTIME_DIR", dir)
        .env("XDG_STATE_HOME", dir)
        // A fake, empty /sys: tests must never read or change this
        // machine's real battery or backlight.
        .env("SIMURVAN_SYSFS_ROOT", dir)
        // No helper programs: every part of the status must degrade to null.
        .env("PATH", dir)
        .output()
        .expect("run simurvan")
}

#[test]
fn status_without_any_helpers_is_still_valid_json() {
    let t = tempfile::tempdir().expect("tmp");
    let o = simurvan_env(&["status"], t.path());
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    for k in [
        "wifi",
        "battery",
        "brightness",
        "power_profile",
        "dnd",
        "night_light",
    ] {
        assert!(v.get(k).is_some(), "{k} missing");
    }
    assert_eq!(v["night_light"], serde_json::Value::Bool(false));
}

#[test]
fn wifi_refuses_bad_names_as_usage_errors() {
    let t = tempfile::tempdir().expect("tmp");
    assert_eq!(code(&simurvan_env(&["wifi", "connect", ""], t.path())), 2);
    assert_eq!(code(&simurvan_env(&["brightness", "101"], t.path())), 2);
    assert_eq!(code(&simurvan_env(&["brightness", "bright"], t.path())), 2);
    assert_eq!(
        code(&simurvan_env(&["brightness", "--restore", "40"], t.path())),
        2
    );
    // A machine without a backlight: a step is a clear usage error, and a
    // restore with nothing saved is a quiet no-op.
    assert_eq!(code(&simurvan_env(&["brightness", "-5"], t.path())), 2);
    assert_eq!(
        code(&simurvan_env(&["brightness", "--restore"], t.path())),
        0
    );
    assert_eq!(
        code(&simurvan_env(&["power-profile", "turbo"], t.path())),
        2
    );
}

/// A fake `nmcli` in `dir` (the only directory on [`simurvan_env`]'s
/// `PATH`) that knows the saved networks `-Guest` (profile `u-guest`) and
/// `--help` (profile `u-help`) and writes the arguments of each call it
/// gets, one call per line, to the returned log.
fn fake_nmcli(dir: &std::path::Path) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt;
    let log = dir.join("nmcli.log");
    let script = format!(
        "#!/bin/sh\n\
         printf '%s\\n' \"$*\" >> '{}'\n\
         case \"$*\" in\n\
         '-t -f UUID,TYPE,TIMESTAMP connection show') printf '%s\\n' 'u-guest:802-11-wireless:0' 'u-help:802-11-wireless:0' ;;\n\
         '-e no -g 802-11-wireless.ssid connection show uuid u-guest') printf '%s\\n' '-Guest' ;;\n\
         '-e no -g 802-11-wireless.ssid connection show uuid u-help') printf '%s\\n' '--help' ;;\n\
         esac\n",
        log.display()
    );
    let nmcli = dir.join("nmcli");
    std::fs::write(&nmcli, script).expect("write nmcli");
    std::fs::set_permissions(&nmcli, std::fs::Permissions::from_mode(0o755)).expect("chmod nmcli");
    log
}

/// The shell passes every network name after `--` (audit SH-L5): before it,
/// clap reads `-Guest` as an unknown option and `--help` as a request for
/// help, which exits 0 without joining or forgetting anything.
#[test]
fn wifi_takes_an_ssid_that_looks_like_an_option_after_double_dash() {
    let t = tempfile::tempdir().expect("temp dir");
    let log = fake_nmcli(t.path());

    // Without `--`: a usage error, and `--help` only prints help.
    assert_eq!(
        code(&simurvan_env(&["wifi", "connect", "-Guest"], t.path())),
        2
    );
    assert_eq!(
        code(&simurvan_env(&["wifi", "forget", "-Guest"], t.path())),
        2
    );
    let help = simurvan_env(&["wifi", "forget", "--help"], t.path());
    assert_eq!(code(&help), 0);
    assert!(String::from_utf8_lossy(&help.stdout).contains("Usage:"));
    assert!(!log.exists(), "nmcli ran without a name after --");

    // After `--`: the name reaches nmcli as it is.
    for args in [
        ["wifi", "connect", "--", "-Guest"],
        ["wifi", "forget", "--", "--help"],
    ] {
        let o = simurvan_env(&args, t.path());
        assert_eq!(
            code(&o),
            0,
            "{args:?}: {}",
            String::from_utf8_lossy(&o.stderr)
        );
    }
    let calls = std::fs::read_to_string(&log).expect("nmcli log");
    let calls: Vec<&str> = calls.lines().collect();
    // The saved networks are matched by their SSID and used by their
    // profile's UUID (audit CR-07).
    assert!(calls.contains(&"connection up uuid u-guest"), "{calls:?}");
    assert!(
        calls.contains(&"connection delete uuid u-help"),
        "{calls:?}"
    );
}

#[test]
fn project_list_reads_system_toml_and_tolerates_absence() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    let fs = f.to_str().expect("utf8");
    let o = simurvan(&["project", "list", "--file", fs]);
    assert_eq!(code(&o), 0);
    assert_eq!(String::from_utf8_lossy(&o.stdout).trim(), "[]");
    std::fs::write(
        &f,
        "schema_version = 1\n[[project]]\nname = \"simurvan\"\npath = \"/home/s/code/simurvan\"\nicon = \"code\"\n",
    )
    .expect("write");
    let o = simurvan(&["project", "list", "--file", fs]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v[0]["name"], "simurvan");
    assert_eq!(v[0]["icon"], "code");

    // `~/` reaches the shell already expanded.
    std::fs::write(
        &f,
        "schema_version = 1\n[[project]]\nname = \"x\"\npath = \"~/code/x\"\n",
    )
    .expect("write");
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["project", "list", "--file", fs])
        .env("HOME", "/home/s")
        .output()
        .expect("run");
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v[0]["path"], "/home/s/code/x");
}

#[test]
fn theme_renders_json_for_the_shell() {
    let o = simurvan(&["theme", "render", "quickshell", "--theme", "lapis"]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v["variant"], "dark");
    assert!(
        v["colors"]["on_accent"]
            .as_str()
            .is_some_and(|s| s.starts_with('#'))
    );
}

#[test]
fn system_changes_refuse_cleanly() {
    let t = tempfile::tempdir().expect("tmp");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .env("HOME", t.path())
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("SUDO_USER")
            .output()
            .expect("run")
    };
    // Usage errors never reach the machine.
    assert_eq!(code(&run(&["rollback"])), 2);
    assert_eq!(code(&run(&["rollback", "3", "--list"])), 2);
    assert_eq!(code(&run(&["rollback", "0"])), 2);
    assert_eq!(code(&run(&["update", "--recover", "--dry-run"])), 2);
    assert_eq!(code(&run(&["update", "--recover", "-y"])), 2);
    assert_eq!(code(&run(&["update", "--reboot-if-needed"])), 2);
    // A state-only update installs nothing and is not a dry run.
    assert_eq!(code(&run(&["update", "--state-only", "--add", "x"])), 2);
    assert_eq!(code(&run(&["update", "--state-only", "--dry-run"])), 2);
    assert_eq!(code(&run(&["update", "--state-only", "--recover"])), 2);
    // A broken system.toml the caller names, or their own when they are
    // not root, stops an update before anything runs. Root with no person
    // behind it reads only /etc/simurvan/system.toml (ADR 0096), so the
    // own-file case holds only for a caller that is not root (CI's Arch
    // container runs the tests as root).
    std::fs::create_dir_all(t.path().join(".config/simurvan")).expect("dir");
    let broken = t.path().join(".config/simurvan/system.toml");
    std::fs::write(&broken, "schema_version = 1\nbogus = 1\n").expect("write");
    let o = run(&["update", "--file", broken.to_str().expect("utf-8 path")]);
    // A file that does not validate is a failed check, exit 1, not a usage
    // error (audit RX-CL-5).
    assert_eq!(code(&o), 1);
    assert!(String::from_utf8_lossy(&o.stderr).contains("simurvan config check"));
    // A file the caller names that is not there (a typo) stops the update
    // too, before the machine is touched: exit 3, never the defaults
    // (audit RX-CL-4).
    let typo = t.path().join(".config/simurvan/sytem.toml");
    let o = run(&[
        "update",
        "--dry-run",
        "--file",
        typo.to_str().expect("utf-8 path"),
    ]);
    assert_eq!(code(&o), 3);
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(
        err.contains("could not read") && err.contains("sytem.toml"),
        "{err}"
    );
    let root = std::fs::read_to_string("/proc/self/status").is_ok_and(|s| {
        s.lines()
            .find_map(|l| l.strip_prefix("Uid:"))
            .and_then(|v| v.split_whitespace().nth(1))
            == Some("0")
    });
    if !root {
        let o = run(&["update"]);
        assert_eq!(code(&o), 1);
        assert!(String::from_utf8_lossy(&o.stderr).contains("simurvan config check"));
    }
}

#[test]
fn hardware_plan_reads_the_machine_and_installs_nothing() {
    // An NVIDIA Turing GPU alone (ADR 0042): the open driver and its
    // kernel arguments, in text and as JSON. The architecture is the test
    // machine's own, so an aarch64 runner sees nouveau instead.
    let t = tempfile::tempdir().expect("tmp");
    let d = t.path().join("sys/bus/pci/devices/0000:01:00.0");
    std::fs::create_dir_all(&d).expect("mkdir");
    for (f, v) in [
        ("class", "0x030000"),
        ("vendor", "0x10de"),
        ("device", "0x1f91"),
    ] {
        std::fs::write(d.join(f), format!("{v}\n")).expect("write");
    }
    let root = t.path().to_str().expect("utf8");
    let o = simurvan(&["hardware", "plan", "--root", root]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = String::from_utf8_lossy(&o.stdout);
    assert!(
        text.starts_with("# Simurvan hardware plan (ADR 0042)"),
        "{text}"
    );
    assert!(text.contains("primary-gpu\t0000:01:00.0\n"), "{text}");
    if cfg!(target_arch = "x86_64") {
        assert!(text.contains("package\tnvidia-open\n"), "{text}");
        assert!(text.contains("cmdline\tnvidia_drm.modeset=1\n"), "{text}");
    } else {
        assert!(text.contains("row\tnvidia-nouveau\t"), "{text}");
    }
    let o = simurvan(&["hardware", "plan", "--json", "--root", root]);
    assert_eq!(code(&o), 0);
    let j: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(j["primary_gpu"], "0000:01:00.0");
    assert!(j["fired"].as_array().is_some_and(|f| f.len() == 1), "{j}");
    // Nothing was written under the root.
    assert!(!t.path().join("etc").exists());
}

/// Audit RX-CL-6: a failed write of the output other than a closed pipe (a
/// full disk behind a redirect) is exit 3 with a line on stderr, as
/// docs/CLI.md says; `hardware plan` exited 0 and `doctor` gave only the
/// checks' status, with nothing said.
#[test]
fn a_full_disk_behind_the_output_is_exit_3() {
    let Ok(full) = std::fs::OpenOptions::new().write(true).open("/dev/full") else {
        return;
    };
    let t = tempfile::tempdir().expect("tmp");
    let root = t.path().to_str().expect("utf8");
    for args in [&["hardware", "plan", "--root", root][..], &["doctor"][..]] {
        let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .stdout(full.try_clone().expect("dup"))
            .output()
            .expect("run");
        assert_eq!(code(&o), 3, "{args:?}");
        let err = String::from_utf8_lossy(&o.stderr);
        assert!(
            err.contains("could not write the output"),
            "{args:?}: {err}"
        );
    }
}

/// An Intel GPU under `root`'s fake `/sys`, and the path of the
/// hardware-plan record under `root` (its directory made, no file).
fn intel_gpu_machine(root: &std::path::Path) -> std::path::PathBuf {
    let d = root.join("sys/bus/pci/devices/0000:00:02.0");
    std::fs::create_dir_all(&d).expect("mkdir");
    for (f, v) in [
        ("class", "0x030000"),
        ("vendor", "0x8086"),
        ("device", "0x9a49"),
    ] {
        std::fs::write(d.join(f), format!("{v}\n")).expect("write");
    }
    let rec = root.join("var/lib/simurvan/hardware-plan.json");
    std::fs::create_dir_all(rec.parent().expect("dir")).expect("mkdir");
    rec
}

#[test]
fn hardware_check_finds_new_hardware_records_it_once_and_installs_nothing() {
    // Installed with no GPU row (the record has none); an Intel GPU found
    // now (ADR 0046). The Intel rows have no architecture condition, so the
    // test reads the same on every runner.
    let t = tempfile::tempdir().expect("tmp");
    let root = t.path().to_str().expect("utf8");
    let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
    assert_eq!(code(&o), 0);
    assert!(
        String::from_utf8_lossy(&o.stdout).starts_with("no hardware plan record"),
        "{o:?}"
    );
    let rec = intel_gpu_machine(t.path());
    let before = "{\"format\":4,\"source\":\"image\",\"rows\":[],\"later\":[]}\n";
    std::fs::write(&rec, before).expect("write");

    // Without --apply: said, nothing written.
    let o = simurvan(&["hardware", "check", "--root", root]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = String::from_utf8_lossy(&o.stdout);
    assert!(
        text.starts_with("new hardware: ")
            && text.contains("intel-media-driver, vpl-gpu-rt, vulkan-intel; installs on its own at the first boot with a network"),
        "{text}"
    );
    assert_eq!(std::fs::read_to_string(&rec).expect("read"), before);

    // With --apply: the row is in the record, as the later path reads it.
    let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
    assert_eq!(code(&o), 0);
    let text = String::from_utf8_lossy(&o.stdout);
    assert!(
        text.contains("recorded in /var/lib/simurvan/hardware-plan.json"),
        "{text}"
    );
    assert!(
        text.contains("waiting for a network: intel-media-driver vpl-gpu-rt vulkan-intel"),
        "{text}"
    );
    let j: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&rec).expect("read")).expect("json");
    assert_eq!(j["format"], 4);
    assert_eq!(j["source"], "image");
    let rows = j["rows"].as_array().expect("rows");
    assert_eq!(rows.len(), 1, "{j}");
    assert_eq!(rows[0]["row"], "intel-gpu");
    assert_eq!(rows[0]["status"], "pending");
    assert_eq!(rows[0]["later"], true);
    assert_eq!(rows[0]["found"], "boot");
    assert_eq!(
        j["later"],
        serde_json::json!(["intel-media-driver", "vpl-gpu-rt", "vulkan-intel"])
    );
    assert!(
        !t.path()
            .join("var/lib/simurvan/hardware-plan.json.new")
            .exists()
    );
    // Nothing else was written under the root (no timer outside "/").
    assert!(!t.path().join("etc").exists());

    // The next boot: nothing new, the record unchanged.
    let after = std::fs::read_to_string(&rec).expect("read");
    let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
    assert_eq!(code(&o), 0);
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "no new hardware since the install\n"
    );
    assert_eq!(std::fs::read_to_string(&rec).expect("read"), after);
}

/// Audit (root boundaries): `hardware check --apply` read, merged and
/// wrote the record with no lock, beside an update's own writes to it. It
/// now holds the record's lock from read to write: while another writer
/// holds it past a short wait, nothing is written, the boot is not held
/// up or failed (exit 0), and the next run records the row.
#[test]
fn hardware_check_writes_the_record_only_under_its_lock() {
    let t = tempfile::tempdir().expect("tmp");
    let root = t.path().to_str().expect("utf8");
    let rec = intel_gpu_machine(t.path());
    let before = "{\"format\":4,\"source\":\"image\",\"rows\":[],\"later\":[]}\n";
    std::fs::write(&rec, before).expect("write");

    // Another writer (an update's record_held) holds the record's lock.
    let dir = t.path().join("run/simurvan/lock");
    std::fs::create_dir_all(&dir).expect("lock dir");
    let held = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(dir.join("hardware-record"))
        .expect("lock file");
    held.try_lock().expect("the lock is free");
    let started = std::time::Instant::now();
    let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
    assert_eq!(code(&o), 0, "{o:?}");
    assert!(started.elapsed() < std::time::Duration::from_secs(10));
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(
        err.contains("is being changed by another simurvan"),
        "{err}"
    );
    assert_eq!(std::fs::read_to_string(&rec).expect("read"), before);
    drop(held);

    let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
    assert_eq!(code(&o), 0, "{o:?}");
    assert!(
        String::from_utf8_lossy(&o.stdout)
            .contains("recorded in /var/lib/simurvan/hardware-plan.json"),
        "{o:?}"
    );
    assert_ne!(std::fs::read_to_string(&rec).expect("read"), before);
}

/// Audit CR-06 (ADR 0067): a damaged record, by hand and at boot, on a
/// machine with an Intel GPU and none of its packages installed.
#[test]
fn a_damaged_hardware_record_is_kept_and_made_again_at_boot() {
    let t = tempfile::tempdir().expect("tmp");
    let root = t.path().to_str().expect("utf8");
    let rec = intel_gpu_machine(t.path());
    // A broken record (audit CR-06, ADR 0067). By hand: the failed code,
    // nothing written, and how to make it again.
    let dir = rec.parent().expect("dir").to_owned();
    for (text, why) in [("", "empty"), ("{", "cut short")] {
        std::fs::write(&rec, text).expect("write");
        let o = simurvan(&["hardware", "check", "--root", root]);
        assert_eq!(code(&o), 1);
        let err = String::from_utf8_lossy(&o.stderr);
        assert!(
            err.contains(&format!(
                "/var/lib/simurvan/hardware-plan.json is damaged ({why}"
            )) && err.contains("neither recorded nor installed")
                && err.contains("nothing changed")
                && err.contains("sudo simurvan hardware check --apply makes it again"),
            "{err}"
        );
        assert_eq!(std::fs::read_to_string(&rec).expect("read"), text);
    }
    // At boot (--apply): kept beside it, made again from the hardware
    // found and what is installed, and the failed code, so the unit shows
    // failed. A second damaged record never overwrites the first kept.
    let kept_of = || {
        let mut names: Vec<String> = std::fs::read_dir(&dir)
            .expect("dir")
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with("hardware-plan.json.damaged"))
            .collect();
        names.sort();
        names
    };
    for (n, (text, why)) in [("", "empty"), ("{", "cut short")].into_iter().enumerate() {
        std::fs::write(&rec, text).expect("write");
        let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
        assert_eq!(code(&o), 1, "{o:?}");
        let err = String::from_utf8_lossy(&o.stderr);
        assert!(
            err.contains(&format!(
                "/var/lib/simurvan/hardware-plan.json is damaged ({why}"
            )) && err.contains("made again from this machine's hardware")
                && err.contains("hardware-plan.json.damaged"),
            "{err}"
        );
        let out = String::from_utf8_lossy(&o.stdout);
        assert!(
            out.contains("waiting for a network: intel-media-driver vpl-gpu-rt vulkan-intel"),
            "{out}"
        );
        let j: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&rec).expect("read")).expect("json");
        assert_eq!(j["format"], 4, "{j}");
        assert_eq!(j["source"], "rebuilt", "{j}");
        assert_eq!(j["rows"][0]["row"], "intel-gpu", "{j}");
        assert_eq!(j["rows"][0]["status"], "pending", "{j}");
        assert_eq!(j["rows"][0]["later"], true, "{j}");
        assert!(
            j["fallback"][0]
                .as_str()
                .is_some_and(|f| f.contains(&format!("damaged ({why}"))),
            "{j}"
        );
        let kept = kept_of();
        assert_eq!(kept.len(), n + 1, "{kept:?}");
        assert_eq!(kept[0], "hardware-plan.json.damaged");
        assert_eq!(
            std::fs::read_to_string(dir.join(&kept[0])).expect("read"),
            "",
            "the first kept is never overwritten"
        );
        if n == 1 {
            assert!(
                kept[1].starts_with("hardware-plan.json.damaged-"),
                "{kept:?}"
            );
            assert_eq!(
                std::fs::read_to_string(dir.join(&kept[1])).expect("read"),
                "{"
            );
        }
        // The next boot reads the record made again: nothing new.
        let o = simurvan(&["hardware", "check", "--apply", "--root", root]);
        assert_eq!(code(&o), 0, "{o:?}");
        assert_eq!(kept_of().len(), n + 1);
    }
}

/// Runs `simurvan` with a stdout whose reader is already gone, the way
/// `simurvan theme render foot | head -0` or a shell that restarted leaves
/// it. Rust ignores SIGPIPE, so the write fails with EPIPE.
fn simurvan_to_closed_stdout(args: &[&str], env: &[(&str, &str)]) -> Output {
    let (reader, writer) = std::io::pipe().expect("pipe");
    drop(reader);
    Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(args)
        .envs(env.iter().copied())
        .stdout(writer)
        .output()
        .expect("run simurvan")
}

#[test]
fn a_reader_that_goes_away_never_makes_a_command_panic() {
    let t = tempfile::tempdir().expect("tmp");
    let f = t.path().join("system.toml");
    let fs = f.to_str().expect("utf8");
    assert_eq!(code(&simurvan(&["config", "init", "--file", fs])), 0);
    let runtime = t.path().to_str().expect("utf8");
    for args in [
        &["theme", "render", "foot"][..],
        &["theme", "list"][..],
        &["theme", "check"][..],
        &["config", "path", "--file", fs][..],
        &["config", "check", "--file", fs][..],
        &["status"][..],
        &["project", "list"][..],
    ] {
        let o = simurvan_to_closed_stdout(args, &[("XDG_RUNTIME_DIR", runtime)]);
        let err = String::from_utf8_lossy(&o.stderr);
        assert_ne!(code(&o), 101, "simurvan {}: {err}", args.join(" "));
        assert!(
            !err.contains("panicked"),
            "simurvan {}: {err}",
            args.join(" ")
        );
    }
}

/// A program `name` in `dir` that runs this shell `body`.
fn fake_program(dir: &std::path::Path, name: &str, body: &str) {
    use std::os::unix::fs::PermissionsExt;
    let p = dir.join(name);
    std::fs::write(&p, format!("#!/bin/sh\n{body}")).expect("write program");
    std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o755)).expect("chmod program");
}

/// The rest of CR-18: the system and machine commands (`state`, `rollback`,
/// `monitors apply`, `machine detect`, `hardware check`, `config init`)
/// printed with `println!`, which panics (exit 101) on a reader that went
/// away and stops the command half way: `machine detect` never wrote the
/// files after the admin's one, `monitors apply` never set the scale it had
/// printed. A closed stdout now changes nothing the command does.
#[test]
fn a_reader_that_goes_away_never_stops_a_system_or_machine_command() {
    let t = tempfile::tempdir().expect("tmp");
    let dir = t.path();
    let bin = dir.join("bin");
    std::fs::create_dir_all(&bin).expect("bin");
    fake_program(
        &bin,
        "snapper",
        r#"printf '%s' '{"root":[{"number":0},{"number":7,"type":"pre","date":"2026-12-10 10:00:00","description":"simurvan update"},{"number":8,"type":"post","pre-number":7,"date":"2026-12-10 10:01:00","description":"simurvan update"}]}'
"#,
    );
    let evals = dir.join("hyprctl.log");
    fake_program(
        &bin,
        "hyprctl",
        &format!(
            r#"case "$1" in
-j) printf '%s' '[{{"name":"eDP-1","width":2560,"height":1600,"physicalWidth":300,"physicalHeight":190,"scale":1.0}},{{"name":"DP-1","width":3840,"height":2160,"physicalWidth":600,"physicalHeight":340,"scale":1.0}}]' ;;
eval) printf '%s\n' "$2" >> '{}'; echo ok ;;
esac
"#,
            evals.display()
        ),
    );
    let path = bin.to_str().expect("utf8");
    // A machine whose monitors.lua is the admin's: `machine detect` says it
    // keeps it, then writes the other three.
    let root = dir.join("root");
    let etc = root.join("etc/simurvan");
    std::fs::create_dir_all(&etc).expect("etc");
    std::fs::create_dir_all(root.join("sys")).expect("sys");
    std::fs::write(etc.join("monitors.lua"), "-- mine\n").expect("admin's file");
    let root_s = root.to_str().expect("utf8");
    let init = dir.join("new/system.toml");
    let init_s = init.to_str().expect("utf8");
    for (args, env) in [
        (&["state"][..], &[][..]),
        (&["rollback", "--list"][..], &[("PATH", path)][..]),
        (
            &["monitors", "apply", "--dry-run"][..],
            &[("PATH", path)][..],
        ),
        (&["monitors", "apply"][..], &[("PATH", path)][..]),
        (&["machine", "detect", "--root", root_s][..], &[][..]),
        (&["hardware", "check", "--root", root_s][..], &[][..]),
        (&["config", "init", "--file", init_s][..], &[][..]),
    ] {
        let o = simurvan_to_closed_stdout(args, env);
        let err = String::from_utf8_lossy(&o.stderr);
        let what = format!("simurvan {}: {:?} {err}", args.join(" "), o.status);
        assert!(!err.contains("panicked"), "{what}");
        assert_ne!(code(&o), 101, "{what}");
        // Nothing here fails but the write: a gone reader is no error.
        if args[0] != "state" {
            assert_eq!(code(&o), 0, "{what}");
        }
    }
    // The work behind the lines was done all the same.
    assert_eq!(
        std::fs::read_to_string(etc.join("monitors.lua")).expect("monitors.lua"),
        "-- mine\n"
    );
    for name in ["env.lua", "client.env", "machine.txt"] {
        let text = std::fs::read_to_string(etc.join(name))
            .unwrap_or_else(|e| panic!("machine detect left {name} unwritten: {e}"));
        assert!(
            text.starts_with("-- Written by") || text.starts_with("# Written by"),
            "{name}: {text}"
        );
    }
    let evals = std::fs::read_to_string(&evals).expect("monitors apply ran hyprctl eval");
    assert_eq!(evals.lines().count(), 2, "{evals}");
    assert!(evals.contains("output = \"eDP-1\""), "{evals}");
    assert!(init.exists(), "config init wrote nothing");
}

#[test]
fn status_works_without_a_runtime_dir() {
    // `sudo simurvan brightness 50`, `simurvan status` over SSH or from a
    // root unit: only `wifi connect` needs XDG_RUNTIME_DIR.
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .arg("status")
        .env_remove("XDG_RUNTIME_DIR")
        .output()
        .expect("run simurvan");
    let err = String::from_utf8_lossy(&o.stderr);
    assert_eq!(code(&o), 0, "{err}");
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("status JSON");
    assert!(v.get("night_light").is_some(), "{v}");
}

/// `wifi connect --password-stdin` from `sudo`, SSH or a root unit: no
/// `$XDG_RUNTIME_DIR` for the 0600 file the password goes through. A usage
/// error (exit 2) said before anything runs: no profile is added, and no
/// program is started (`PATH` is an empty directory).
#[test]
fn wifi_connect_with_a_password_and_no_runtime_dir_is_a_usage_error() {
    use std::io::Write as _;
    let t = tempfile::tempdir().expect("tmp");
    let mut child = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["wifi", "connect", "Home", "--password-stdin"])
        .env_remove("XDG_RUNTIME_DIR")
        .env("HOME", t.path())
        .env("PATH", t.path())
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .expect("run simurvan");
    child
        .stdin
        .take()
        .expect("stdin")
        .write_all(b"correct horse\n")
        .expect("write");
    let o = child.wait_with_output().expect("wait");
    let err = String::from_utf8_lossy(&o.stderr);
    assert_eq!(code(&o), 2, "{err}");
    assert_eq!(
        err,
        "error: XDG_RUNTIME_DIR is not set; run this from your desktop session, not with sudo\n"
    );
    assert_eq!(String::from_utf8_lossy(&o.stdout), "");
}

#[test]
fn doctor_under_sudo_checks_the_invoking_users_config() {
    // sudo on Arch sets HOME=/root; SUDO_USER names the person. Any
    // account of this machine other than root stands in for them.
    let passwd = std::fs::read_to_string("/etc/passwd").expect("passwd");
    let (user, home) = passwd
        .lines()
        .find_map(|l| {
            let f: Vec<&str> = l.split(':').collect();
            (f.len() >= 7 && f[0] != "root" && f[5].starts_with('/') && f[5] != "/")
                .then(|| (f[0].to_owned(), f[5].to_owned()))
        })
        .expect("a non-root account with a home");
    let t = tempfile::tempdir().expect("tmp");
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .arg("doctor")
        .env("HOME", t.path())
        .env_remove("XDG_CONFIG_HOME")
        .env("SUDO_USER", &user)
        .output()
        .expect("run simurvan doctor");
    let out = String::from_utf8_lossy(&o.stdout);
    let want = format!("{home}/.config/simurvan/system.toml");
    let root_s = t.path().to_str().expect("utf8");
    assert!(out.contains(&want), "want {want}:\n{out}");
    assert!(!out.contains(root_s), "checked root's config:\n{out}");
}

#[test]
fn render_output_through_a_symlink_keeps_the_link_and_writes_its_target() {
    // Dotfile managers (stow, chezmoi) link ~/.config/foot/... to their own
    // tree; setup-user renders there at every login.
    let t = tempfile::tempdir().expect("tmp");
    let dots = t.path().join("dots");
    std::fs::create_dir_all(&dots).expect("mkdir");
    let real = dots.join("real.ini");
    std::fs::write(&real, "old\n").expect("write");
    let cfg = t.path().join("config/foot");
    std::fs::create_dir_all(&cfg).expect("mkdir");
    let link = cfg.join("simurvan-theme.ini");
    std::os::unix::fs::symlink("../../dots/real.ini", &link).expect("symlink");
    let ls = link.to_str().expect("utf8");
    assert_eq!(
        code(&simurvan(&["theme", "render", "foot", "--output", ls])),
        0
    );
    let meta = std::fs::symlink_metadata(&link).expect("lstat");
    assert!(
        meta.file_type().is_symlink(),
        "the link became a plain file"
    );
    let text = std::fs::read_to_string(&real).expect("read");
    assert_ne!(text, "old\n");
    assert!(text.contains("simurvan theme render foot"), "{text}");
    // No temp file is left next to the link or the target.
    for dir in [&cfg, &dots] {
        let left: Vec<_> = std::fs::read_dir(dir)
            .expect("ls")
            .filter_map(Result::ok)
            .filter(|e| e.file_name().to_string_lossy().contains(".tmp-"))
            .collect();
        assert!(left.is_empty(), "{left:?}");
    }
}

#[test]
fn render_without_a_theme_uses_appearance_theme_from_system_toml() {
    // ADR 0064: system.toml's appearance.theme is the theme setup-user
    // renders; --theme (and SIMURVAN_THEME in setup-user) still overrides.
    let t = tempfile::tempdir().expect("tmp");
    let cfg = t.path().join(".config/simurvan");
    std::fs::create_dir_all(&cfg).expect("mkdir");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .env("HOME", t.path())
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("SUDO_USER")
            .output()
            .expect("run simurvan")
    };
    std::fs::write(
        cfg.join("system.toml"),
        "schema_version = 1\n[appearance]\ntheme = \"lapis\"\n",
    )
    .expect("write");
    let o = run(&["theme", "render", "foot"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(String::from_utf8_lossy(&o.stdout).contains("--theme lapis"));
    let o = run(&["theme", "render", "foot", "--theme", "porcelain"]);
    assert!(String::from_utf8_lossy(&o.stdout).contains("--theme porcelain"));
    // A config that is not valid is said, never rendered as the default.
    std::fs::write(
        cfg.join("system.toml"),
        "schema_version = 1\n[appearance]\ntheme = \"lajvrad\"\n",
    )
    .expect("write");
    let o = run(&["theme", "render", "foot"]);
    assert_eq!(code(&o), 1);
    assert_eq!(String::from_utf8_lossy(&o.stdout), "");
    assert!(String::from_utf8_lossy(&o.stderr).contains("appearance.theme"));
    // No system.toml at all: the default theme.
    std::fs::remove_file(cfg.join("system.toml")).expect("rm");
    let o = run(&["theme", "render", "foot"]);
    assert_eq!(code(&o), 0);
    assert!(String::from_utf8_lossy(&o.stdout).contains("--theme sunset"));
}

/// ADR 0230: the New project panel's git folders, newest first, a known
/// one named by its project; and what one typed folder is, with Tab's next.
#[test]
fn project_suggest_and_folder_answer_the_new_project_panel() {
    let t = tempfile::tempdir().expect("tmp");
    let home = t.path().join("home");
    for (repo, head) in [
        ("code/web", "ref: refs/heads/main\n"),
        ("notes", "ref: refs/heads/dev\n"),
    ] {
        std::fs::create_dir_all(home.join(repo).join(".git")).expect("mkdir");
        std::fs::write(home.join(repo).join(".git/HEAD"), head).expect("head");
    }
    std::fs::create_dir_all(home.join("photos")).expect("mkdir");
    let f = t.path().join("system.toml");
    std::fs::write(
        &f,
        "schema_version = 1\n[[project]]\nname = \"site\"\npath = \"~/code/web\"\n",
    )
    .expect("write");
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .env("HOME", &home)
            .output()
            .expect("run")
    };
    let fs = f.to_str().expect("utf8");
    let o = run(&["project", "suggest", "--file", fs]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    let list = v.as_array().expect("array");
    assert_eq!(list.len(), 2, "{v}");
    let web = list
        .iter()
        .find(|x| x["path"].as_str().is_some_and(|p| p.ends_with("/code/web")))
        .expect("web");
    assert_eq!(web["branch"], "main");
    assert_eq!(web["project"], "site");
    assert_eq!(web["git"], true);

    let typed = format!("{}/ph", home.display());
    let o = run(&["project", "folder", "--file", fs, "--", &typed]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v["folder"], false);
    assert_eq!(v["next"][0], format!("{}/photos/", home.display()));
    let notes = home.join("notes");
    let o = run(&[
        "project",
        "folder",
        "--file",
        fs,
        "--",
        notes.to_str().expect("utf8"),
    ]);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(v["branch"], "dev");
    assert_eq!(v["project"], serde_json::Value::Null);
}

/// ADR 0251: the Themes room reads every theme from `theme list --json`,
/// in its order, each with its words, dark or light, picture and the
/// colours its card is drawn in.
#[test]
fn theme_list_json_gives_the_themes_room_every_theme_in_its_order() {
    let o = simurvan(&["theme", "list", "--json"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    let list = v.as_array().expect("a list");
    let names: Vec<&str> = list.iter().map(|t| t["name"].as_str().unwrap()).collect();
    assert_eq!(
        names,
        [
            "night",
            "porcelain",
            "lapis",
            "soar",
            "calm",
            "sunrise",
            "lagoon",
            "valley",
            "dawn",
            "sunset"
        ]
    );
    for t in list {
        let name = t["name"].as_str().unwrap();
        assert!(!t["display_name"].as_str().unwrap().is_empty(), "{name}");
        assert!(
            !t["description"].as_str().unwrap().is_empty(),
            "{name}: words"
        );
        assert!(
            ["dark", "light"].contains(&t["variant"].as_str().unwrap()),
            "{name}"
        );
        for k in [
            "base", "surface", "raised", "border", "text", "muted", "accent",
        ] {
            let c = t["colors"][k].as_str().unwrap_or_default();
            assert!(c.len() == 7 && c.starts_with('#'), "{name}: {k} = {c}");
        }
        match t["wallpaper"].as_str() {
            // ADR 0400: in the theme's own folder.
            Some(w) => assert!(
                w.starts_with(&format!("/usr/share/simurvan/themes/{name}/wallpapers/")),
                "{name}: {w}"
            ),
            None => assert!(t["wallpaper"].is_null(), "{name}"),
        }
    }
    let sunset = list.iter().find(|t| t["name"] == "sunset").unwrap();
    assert_eq!(
        sunset["wallpaper"],
        "/usr/share/simurvan/themes/sunset/wallpapers/1-sunset.jpg"
    );
    assert_eq!(sunset["description"], "Ember dusk, coral");
}

fn simurvan_in(config: &std::path::Path, args: &[&str]) -> Output {
    Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(args)
        .env("XDG_CONFIG_HOME", config)
        // CodeRabbit on #414: never the developer's own state folder, where
        // a fallback note may be cleared.
        .env("XDG_STATE_HOME", config.join(".state"))
        .output()
        .expect("run simurvan")
}

/// ADR 0252: `theme new` starts a theme of one's own from another; it is
/// in the list the Themes room reads, after the built-in ones, marked as
/// theirs, and it checks, by name or by its file.
#[test]
fn theme_new_starts_an_own_theme_the_room_lists() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    let o = simurvan_in(config, &["theme", "new", "forest-night", "--from", "night"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let file = config.join("simurvan/themes/forest-night/theme.toml");
    let text = std::fs::read_to_string(&file).unwrap();
    assert!(text.contains("name = \"forest-night\"\n"), "{text}");
    assert!(text.contains("display_name = \"Forest Night\"\n"), "{text}");
    assert!(
        text.contains("description = \"My own, from Night\"\n"),
        "{text}"
    );
    assert!(String::from_utf8_lossy(&o.stdout).contains("forest-night/theme.toml"));

    let o = simurvan_in(config, &["theme", "list", "--json"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    let list = v.as_array().unwrap();
    assert_eq!(list.len(), 11);
    assert_eq!(list[10]["name"], "forest-night");
    assert_eq!(list[10]["own"], true);
    assert_eq!(list[0]["own"], false);

    let o = simurvan_in(config, &["theme", "check", "forest-night"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stdout));
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "forest-night: ok, high readability\n"
    );
    let o = simurvan_in(config, &["theme", "check", file.to_str().unwrap()]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    // ADR 0283: the folder checks too, as a pull request's would.
    let folder = file.parent().unwrap().to_str().unwrap().to_owned();
    let o = simurvan_in(config, &["theme", "check", &folder]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "forest-night: ok, high readability\n"
    );
    let o = simurvan_in(
        config,
        &["theme", "render", "quickshell", "--theme", "forest-night"],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(String::from_utf8_lossy(&o.stdout).contains("\"name\": \"forest-night\""));
}

/// ADR 0252: never over a file that is there, never a built-in's earlier
/// name (ADR 0354: its own name is allowed and wears over it), and a theme
/// that fails its checks is offered with its notice (ADR 0381), or left out
/// of the room's list when system.toml's theme.strict is on.
#[test]
fn theme_new_refuses_a_taken_name_and_the_room_leaves_out_a_failing_theme() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "shab"])), 2);
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "Bad Name"])), 2);
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "mine"])), 0);
    let file = config.join("simurvan/themes/mine/theme.toml");
    std::fs::write(
        &file,
        std::fs::read_to_string(&file).unwrap() + "\n# kept\n",
    )
    .unwrap();
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "mine"])), 2);
    assert!(
        std::fs::read_to_string(&file)
            .unwrap()
            .ends_with("# kept\n")
    );

    // Unreadable text: muted the same as the base.
    let text = std::fs::read_to_string(&file).unwrap();
    let base = text
        .lines()
        .find(|l| l.trim_start().starts_with("base "))
        .and_then(|l| l.split('"').nth(1))
        .unwrap()
        .to_owned();
    let broken: String = text
        .lines()
        .map(|l| {
            if l.trim_start().starts_with("muted ") {
                format!("muted       = \"{base}\"")
            } else {
                l.to_owned()
            }
        })
        .collect::<Vec<_>>()
        .join("\n");
    std::fs::write(&file, broken).unwrap();
    // A notice, never a refusal (ADR 0399); --strict fails on it.
    let o = simurvan_in(config, &["theme", "check", "mine"]);
    assert_eq!(code(&o), 0);
    assert!(String::from_utf8_lossy(&o.stdout).contains("muted on"));
    let o = simurvan_in(config, &["theme", "check", "--strict", "mine"]);
    assert_eq!(code(&o), 1);
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    let mine = v
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == "mine")
        .expect("offered with its notice");
    assert!(
        mine["notice"].as_str().unwrap().contains("muted on"),
        "{mine}"
    );
    std::fs::write(
        config.join("simurvan/system.toml"),
        "schema_version = 1\n[theme]\nstrict = true\n",
    )
    .unwrap();
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    assert_eq!(code(&o), 0);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    assert!(v.as_array().unwrap().iter().all(|t| t["name"] != "mine"));
    assert!(String::from_utf8_lossy(&o.stderr).contains("warning: mine"));
}

/// Greptile on #301: a theme whose words run over several lines is still
/// copied, written from its table.
#[test]
fn theme_new_copies_a_theme_with_words_over_several_lines() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "first"])), 0);
    let file = config.join("simurvan/themes/first/theme.toml");
    // Over several lines, read as one (a theme's words are one line of
    // plain words, ADR 0283).
    let text = std::fs::read_to_string(&file).unwrap().replace(
        "description = \"My own, from Sunset\"",
        "description = \"\"\"\nWarm, \\\n    and low\"\"\"",
    );
    std::fs::write(&file, text).unwrap();
    assert_eq!(code(&simurvan_in(config, &["theme", "check", "first"])), 0);
    let o = simurvan_in(config, &["theme", "new", "second", "--from", "first"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let o = simurvan_in(config, &["theme", "check", "second"]);
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "second: ok, high readability\n"
    );
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    let second = v
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == "second")
        .unwrap()
        .clone();
    assert_eq!(second["description"], "My own, from First");
}

/// Greptile on #301: a copy of system.toml anywhere, read with the
/// person's own rights, may name their own theme.
#[test]
fn a_copied_system_toml_may_name_the_readers_own_theme() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    assert_eq!(
        code(&simurvan_in(config, &["theme", "new", "forest-night"])),
        0
    );
    let elsewhere = tempfile::tempdir().unwrap();
    let copy = elsewhere.path().join("copy.toml");
    std::fs::write(
        &copy,
        "schema_version = 1\n[appearance]\ntheme = \"forest-night\"\n",
    )
    .unwrap();
    let o = simurvan_in(
        config,
        &["config", "check", "--file", copy.to_str().unwrap()],
    );
    assert_eq!(
        code(&o),
        0,
        "{}{}",
        String::from_utf8_lossy(&o.stdout),
        String::from_utf8_lossy(&o.stderr)
    );
    let o = simurvan_in(
        config,
        &[
            "config",
            "get",
            "appearance.theme",
            "--file",
            copy.to_str().unwrap(),
        ],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(String::from_utf8_lossy(&o.stdout).contains("forest-night"));
}

/// ADR 0283: a theme started from a built-in one with a picture wears that
/// picture by name; a theme of seeds alone checks and renders; a hostile
/// title is refused before anything is written.
#[test]
fn theme_new_keeps_the_picture_and_a_theme_of_seeds_works() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    let o = simurvan_in(config, &["theme", "new", "dusk", "--from", "sunset"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = std::fs::read_to_string(config.join("simurvan/themes/dusk/theme.toml")).unwrap();
    assert!(text.contains("wallpaper = \"sunset.jpg\"\n"), "{text}");
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    let dusk = v
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == "dusk")
        .unwrap()
        .clone();
    assert_eq!(
        dusk["wallpaper"],
        "/usr/share/simurvan/themes/sunset/wallpapers/1-sunset.jpg"
    );
    assert!(dusk["preview"].is_null());

    let grove = config.join("simurvan/themes/grove");
    std::fs::create_dir_all(grove.join("wallpapers")).unwrap();
    std::fs::write(
        grove.join("colors.toml"),
        "name = \"grove\"\ndisplay_name = \"Grove\"\ndescription = \"Moss, amber\"\n\n[seed]\nbase = \"#16201A\"\ntext = \"#E4EADF\"\naccent = \"#D8A657\"\nmode = \"dark\"\n",
    )
    .unwrap();
    image::RgbImage::from_pixel(48, 27, image::Rgb([40, 90, 50]))
        .save_with_format(
            grove.join("wallpapers/1-grove.jpg"),
            image::ImageFormat::Jpeg,
        )
        .unwrap();
    let o = simurvan_in(config, &["theme", "check", "grove"]);
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "grove: ok, high readability\n"
    );
    // ADR 0357: before a still is made, the lock screen shows the picture;
    // once it is, the person's still, and the still made for this theme is
    // its picture.
    let o = simurvan_in(config, &["theme", "render", "hyprlock", "--theme", "grove"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let want = format!(
        "$simurvan_wallpaper = {}\n",
        grove.join("wallpapers/1-grove.jpg").display()
    );
    assert!(String::from_utf8_lossy(&o.stdout).contains(&want));
    let still = config.join(".state/simurvan/still.png");
    let o = simurvan_in(config, &["theme", "still", "--theme", "grove"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        format!("{}\n", still.display())
    );
    let img = image::open(&still).unwrap();
    assert_eq!((img.width(), img.height()), (48, 27));
    let o = simurvan_in(config, &["theme", "render", "hyprlock", "--theme", "grove"]);
    let want = format!("$simurvan_wallpaper = {}\n", still.display());
    assert!(String::from_utf8_lossy(&o.stdout).contains(&want));

    let o = simurvan_in(
        config,
        &["theme", "new", "odd", "--title", "x\"]] os.execute(\"y\")"],
    );
    assert_eq!(code(&o), 2);
    assert!(!config.join("simurvan/themes/odd").exists());
}

/// ADR 0283: an override that could run something is refused by name and
/// reason; the theme is left out of the room, never half read.
#[test]
fn an_override_that_could_run_is_refused() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    assert_eq!(code(&simurvan_in(config, &["theme", "new", "mine"])), 0);
    let over = config.join("simurvan/themes/mine/override");
    std::fs::create_dir_all(&over).unwrap();
    std::fs::write(over.join("hyprlock.conf"), "exec = rm -rf ~\n").unwrap();
    let o = simurvan_in(config, &["theme", "check", "mine"]);
    assert_ne!(code(&o), 0);
    assert!(String::from_utf8_lossy(&o.stderr).contains("hyprlock's config can run commands"));
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    assert!(v.as_array().unwrap().iter().all(|t| t["name"] != "mine"));
    std::fs::remove_file(over.join("hyprlock.conf")).unwrap();
    std::fs::write(over.join("btop.theme"), "theme[main_bg]=\"#000000\"\n").unwrap();
    let o = simurvan_in(config, &["theme", "render", "btop", "--theme", "mine"]);
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "theme[main_bg]=\"#000000\"\n"
    );
}

/// Greptile on #337: `theme new --from` copies the theme it names, from the
/// file it was read from, with the picture beside it and its overrides.
#[test]
fn theme_new_from_an_own_theme_copies_its_file_picture_and_overrides() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    assert_eq!(
        code(&simurvan_in(
            config,
            &["theme", "new", "seed-of", "--from", "night"]
        )),
        0
    );
    let night = std::fs::read_to_string(config.join("simurvan/themes/seed-of/theme.toml")).unwrap();
    let themes = config.join("simurvan/themes");
    // A single-file theme `mine` with a picture beside it, and a
    // single-file theme named `colors` whose file is colors.toml.
    let mine = night
        .replace("name = \"seed-of\"", "name = \"mine\"")
        .replace(
            "variant = \"dark\"",
            "variant = \"dark\"\nwallpaper = \"mine.jpg\"",
        );
    std::fs::write(themes.join("mine.toml"), &mine).unwrap();
    std::fs::write(themes.join("mine.jpg"), b"jpeg").unwrap();
    let colors = night
        .replace("name = \"seed-of\"", "name = \"colors\"")
        .replace("#14171D", "#101010");
    std::fs::write(themes.join("colors.toml"), colors).unwrap();
    let o = simurvan_in(config, &["theme", "new", "copy", "--from", "mine"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let copied = std::fs::read_to_string(themes.join("copy/theme.toml")).unwrap();
    assert!(
        copied.contains("\"#14171D\""),
        "copied mine, not colors: {copied}"
    );
    assert!(themes.join("copy/mine.jpg").is_file());
    let o = simurvan_in(config, &["theme", "list", "--json"]);
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).unwrap();
    let copy = v
        .as_array()
        .unwrap()
        .iter()
        .find(|t| t["name"] == "copy")
        .unwrap()
        .clone();
    assert_eq!(
        copy["wallpaper"],
        themes.join("copy/mine.jpg").display().to_string()
    );

    // A folder theme's override comes along.
    let over = themes.join("seed-of/override");
    std::fs::create_dir_all(&over).unwrap();
    std::fs::write(over.join("btop.theme"), "theme[main_bg]=\"#000000\"\n").unwrap();
    assert_eq!(
        code(&simurvan_in(
            config,
            &["theme", "new", "again", "--from", "seed-of"]
        )),
        0
    );
    assert_eq!(
        std::fs::read_to_string(themes.join("again/override/btop.theme")).unwrap(),
        "theme[main_bg]=\"#000000\"\n"
    );
}

/// Review on #401: the shell reads the fonts in use at its start, cheaply
/// and without marking the list as seen: `font current --json` reads the
/// room's file alone, the defaults when there is none.
#[test]
fn font_current_reads_the_choice_and_marks_nothing_seen() {
    let home = std::env::temp_dir().join(format!("simurvan-font-current-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&home);
    let conf = home.join(".config/fontconfig/conf.d");
    std::fs::create_dir_all(&conf).expect("dirs");
    let run = || {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(["font", "current", "--json"])
            .env("HOME", &home)
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("XDG_STATE_HOME")
            .output()
            .expect("run simurvan")
    };
    let o = run();
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let j: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    assert_eq!(j["interface"], "Inter");
    std::fs::write(
        conf.join("60-simurvan-fonts.conf"),
        simurvan_cli_conf("Nimbus Sans", "JetBrains Mono"),
    )
    .expect("write");
    let j: serde_json::Value = serde_json::from_slice(&run().stdout).expect("json");
    assert_eq!(j["interface"], "Nimbus Sans");
    assert_eq!(j["mono"], "JetBrains Mono");
    assert!(
        !home.join(".local/state/simurvan/fonts-seen").exists(),
        "current never writes the seen list"
    );
    let _ = std::fs::remove_dir_all(&home);
}

fn simurvan_cli_conf(interface: &str, mono: &str) -> String {
    format!(
        "<?xml version=\"1.0\"?>\n<fontconfig>\n  <alias>\n    <family>sans-serif</family>\n    <prefer>\n      <family>{interface}</family>\n      <family>Vazirmatn</family>\n    </prefer>\n  </alias>\n  <alias>\n    <family>monospace</family>\n    <prefer>\n      <family>{mono}</family>\n      <family>Vazirmatn</family>\n    </prefer>\n  </alias>\n</fontconfig>\n"
    )
}

/// `simurvan update --status` (ADR 0368): whether an update runs, read
/// without root from its live lock owner; a usage error beside anything
/// that runs one.
#[test]
fn update_status_is_one_json_line_without_root() {
    let o = simurvan(&["update", "--status"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("one JSON line");
    assert!(v["running"].is_boolean(), "{v}");
    assert_eq!(code(&simurvan(&["update", "--status", "-y"])), 2);
    assert_eq!(code(&simurvan(&["update", "--status", "--recover"])), 2);
    assert_eq!(code(&simurvan(&["update", "--status", "--dry-run"])), 2);
}

#[test]
fn update_with_a_channel_checks_its_settings_before_it_switches() {
    // A --file that is not there stops the update before the channel is
    // touched: exit 3, as the update itself says it, and no root asked
    // for (the switch would need it) (ADR 0374, review on #460).
    let o = simurvan(&[
        "update",
        "--channel",
        "edge",
        "--file",
        "/nonexistent/simurvan-test/system.toml",
    ]);
    assert_eq!(code(&o), 3, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(
        !String::from_utf8_lossy(&o.stderr).contains("needs root"),
        "settings are checked first"
    );
    // --status with --channel is a usage error, never a silent success.
    assert_eq!(
        code(&simurvan(&["update", "--status", "--channel", "edge"])),
        2
    );
}

/// Greptile on #465 (ADR 0378): the Themes room tries a theme on with
/// `theme render quickshell --chosen`, so it shows the colours the theme
/// will be worn in once kept: with Glass chosen, settled as `theme apply`
/// settles it; without `--chosen`, the bare theme as before.
#[test]
fn theme_render_chosen_wears_the_appearance_choices() {
    let t = tempfile::tempdir().expect("tmp");
    let dir = t.path().join("simurvan");
    std::fs::create_dir_all(&dir).expect("mkdir");
    std::fs::write(dir.join("appearance.json"), "{\"glass\": true}\n").expect("write");
    let render = |chosen: bool| {
        let mut args = vec!["theme", "render", "quickshell", "--theme", "night"];
        if chosen {
            args.push("--chosen");
        }
        let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(&args)
            .env("XDG_CONFIG_HOME", t.path())
            .output()
            .expect("run simurvan");
        assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
        let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("JSON");
        v["colors"]["muted"].as_str().expect("muted").to_owned()
    };
    let bare = simurvan_theme::builtin("night")
        .expect("night")
        .expect("parses");
    let mut glassy = bare.clone();
    glassy.glass = true;
    glassy.settle_choices(false);
    assert_ne!(
        glassy.colors.muted, bare.colors.muted,
        "Glass moves Night's muted"
    );
    assert_eq!(render(true), glassy.colors.muted.to_string());
    assert_eq!(render(false), bare.colors.muted.to_string());
}

/// `theme apply` in a home of its own under `t`, with only `path` to find
/// programs in and no greeter helper.
fn theme_apply_in(t: &std::path::Path, path: &std::path::Path, hyprland: bool) -> Output {
    simurvan_home(t, path, hyprland, &["theme", "apply", "--theme", "lapis"])
}

/// `simurvan args` in a home of its own under `t`, with only `path` to
/// find programs in and no greeter helper.
fn simurvan_home(
    t: &std::path::Path,
    path: &std::path::Path,
    hyprland: bool,
    args: &[&str],
) -> Output {
    let mut c = simurvan_home_cmd(t, path, args);
    if hyprland {
        c.env("HYPRLAND_INSTANCE_SIGNATURE", "test");
    }
    c.output().expect("run")
}

/// [`simurvan_home`]'s command, not yet run, outside Hyprland.
fn simurvan_home_cmd(t: &std::path::Path, path: &std::path::Path, args: &[&str]) -> Command {
    let mut c = Command::new(env!("CARGO_BIN_EXE_simurvan"));
    c.args(args)
        .env("HOME", t)
        .env("XDG_CONFIG_HOME", t.join(".config"))
        .env("XDG_DATA_HOME", t.join(".local/share"))
        .env("XDG_STATE_HOME", t.join(".local/state"))
        .env("XDG_RUNTIME_DIR", t.join("run"))
        .env("SIMURVAN_PKEXEC", t.join("no-pkexec"))
        .env("PATH", path)
        .env_remove("SUDO_USER")
        .env_remove("HYPRLAND_INSTANCE_SIGNATURE");
    c
}

/// ADR 0380 (audit TH-7): when `theme apply` writes Hyprland's theme file,
/// the running Hyprland reads its config again (`hyprctl reload`), so the
/// person's `user.lua` still comes after the theme; not while an update
/// holds the desktop paused.
#[test]
fn theme_apply_tells_a_running_hyprland() {
    use std::os::unix::fs::PermissionsExt as _;
    let t = tempfile::tempdir().expect("tmp");
    let bin = t.path().join("bin");
    std::fs::create_dir_all(&bin).expect("bin");
    let seen = t.path().join("hyprctl-args");
    let hyprctl = bin.join("hyprctl");
    std::fs::write(
        &hyprctl,
        format!("#!/bin/sh\nprintf '%s\\n' \"$@\" >> '{}'\n", seen.display()),
    )
    .expect("hyprctl");
    std::fs::set_permissions(&hyprctl, std::fs::Permissions::from_mode(0o755)).expect("mode");
    let o = theme_apply_in(t.path(), &bin, true);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(t.path().join(".config/hypr/simurvan-theme.lua").is_file());
    let args = std::fs::read_to_string(&seen).expect("hyprctl was run");
    assert_eq!(args, "reload\n");

    // Nothing changed: nothing written, Hyprland not asked again.
    std::fs::remove_file(&seen).expect("rm");
    assert_eq!(code(&theme_apply_in(t.path(), &bin, true)), 0);
    assert!(!seen.exists());
}

/// Without a Hyprland (a TTY, before the desktop) or with one that does
/// not answer, the theme is applied and nothing is said about it.
#[test]
fn theme_apply_without_hyprland_is_quiet() {
    use std::os::unix::fs::PermissionsExt as _;
    for hyprland in [false, true] {
        let t = tempfile::tempdir().expect("tmp");
        let bin = t.path().join("bin");
        std::fs::create_dir_all(&bin).expect("bin");
        if hyprland {
            // A Hyprland that is gone: hyprctl fails.
            let hyprctl = bin.join("hyprctl");
            std::fs::write(
                &hyprctl,
                "#!/bin/sh\necho 'HYPRLAND_INSTANCE_SIGNATURE invalid' >&2\nexit 1\n",
            )
            .expect("hyprctl");
            std::fs::set_permissions(&hyprctl, std::fs::Permissions::from_mode(0o755))
                .expect("mode");
        }
        let o = theme_apply_in(t.path(), &bin, hyprland);
        assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
        assert!(
            !String::from_utf8_lossy(&o.stderr).contains("hyprctl"),
            "{}",
            String::from_utf8_lossy(&o.stderr)
        );
        assert!(t.path().join(".config/hypr/simurvan-theme.lua").is_file());
    }
}

/// ADR 0380: while an update holds the desktop paused (desktop-reload
/// --pause), the file is written and Hyprland is not asked: the update's
/// own reload reads it.
#[test]
fn theme_apply_leaves_a_paused_desktop_alone() {
    use std::os::unix::fs::PermissionsExt as _;
    let t = tempfile::tempdir().expect("tmp");
    let bin = t.path().join("bin");
    std::fs::create_dir_all(&bin).expect("bin");
    let seen = t.path().join("hyprctl-args");
    let hyprctl = bin.join("hyprctl");
    std::fs::write(
        &hyprctl,
        format!("#!/bin/sh\nprintf '%s\\n' \"$@\" >> '{}'\n", seen.display()),
    )
    .expect("hyprctl");
    std::fs::set_permissions(&hyprctl, std::fs::Permissions::from_mode(0o755)).expect("mode");
    let paused = t.path().join("run/hypr/test");
    std::fs::create_dir_all(&paused).expect("instance dir");
    std::fs::write(paused.join("simurvan-paused"), "").expect("mark");
    let o = simurvan_home(
        t.path(),
        &bin,
        true,
        &["theme", "apply", "--theme", "porcelain"],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(!seen.exists());
}

/// Review on #464: a theme change's reload drops a screen change being
/// tried (it lives only in the running Hyprland), so its rules are put
/// back on top, after the reload.
#[test]
fn theme_apply_keeps_a_screen_change_being_tried() {
    use std::os::unix::fs::PermissionsExt as _;
    let t = tempfile::tempdir().expect("tmp");
    let bin = t.path().join("bin");
    std::fs::create_dir_all(&bin).expect("bin");
    let seen = t.path().join("hyprctl-args");
    let hyprctl = bin.join("hyprctl");
    std::fs::write(
        &hyprctl,
        format!(
            "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '{}'\necho ok\n",
            seen.display()
        ),
    )
    .expect("hyprctl");
    std::fs::set_permissions(&hyprctl, std::fs::Permissions::from_mode(0o755)).expect("mode");
    let run = t.path().join("run/simurvan");
    std::fs::create_dir_all(&run).expect("run");
    std::fs::write(
        run.join("monitor-trial.json"),
        r#"{"id":"t1","before":["back"],"after":["tried"],"until":18446744073709551615}"#,
    )
    .expect("trial");
    let o = theme_apply_in(t.path(), &bin, true);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(
        std::fs::read_to_string(&seen).expect("hyprctl was run"),
        "reload\neval\ntried\n"
    );
    assert!(run.join("monitor-trial.json").exists());
}

/// ADR 0380 (review on #464): an Appearance change that cannot hold the
/// theme lock changes nothing: not appearance.json, not look.lua.
#[test]
fn an_appearance_change_that_cannot_hold_the_lock_changes_nothing() {
    let t = tempfile::tempdir().expect("tmp");
    let bin = t.path().join("bin");
    std::fs::create_dir_all(&bin).expect("bin");
    let state = t.path().join(".local/state/simurvan");
    std::fs::create_dir_all(&state).expect("state");
    let lock = std::fs::File::create(state.join("theme-apply.lock")).expect("lock");
    lock.lock().expect("held");
    let o = simurvan_home(
        t.path(),
        &bin,
        false,
        &["appearance", "set", "--glass", "on"],
    );
    assert_eq!(code(&o), 3, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(!t.path().join(".config/simurvan/appearance.json").exists());
    assert!(!t.path().join(".config/simurvan/look.lua").exists());
    drop(lock);
    let o = simurvan_home(
        t.path(),
        &bin,
        false,
        &["appearance", "set", "--glass", "on"],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(t.path().join(".config/simurvan/appearance.json").is_file());
}

/// ADR 0398, fast paths: a switch to a theme with a picture does not wait
/// for the lock screen's still; it is made just after, in a process of
/// its own, and the lock screen's file names it once it is there (before,
/// the file kept naming the picture until the next apply).
#[test]
fn a_switch_never_waits_for_the_still_and_the_lock_screen_names_it_once_made() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    let big = h.join(".config/simurvan/themes/big");
    std::fs::create_dir_all(big.join("wallpapers")).unwrap();
    std::fs::write(
        big.join("theme.toml"),
        "name = \"big\"\n\n[seed]\nbase   = \"#141A17\"\ntext   = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n",
    )
    .unwrap();
    image::RgbImage::from_pixel(640, 360, image::Rgb([20, 40, 30]))
        .save_with_format(big.join("wallpapers/1-big.jpg"), image::ImageFormat::Jpeg)
        .unwrap();
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["theme", "set", "big"])
        .env("HOME", h)
        .env("XDG_CONFIG_HOME", h.join(".config"))
        .env("XDG_STATE_HOME", h.join(".local/state"))
        .env("XDG_DATA_HOME", h.join(".local/share"))
        .env("XDG_CACHE_HOME", h.join(".cache"))
        .env_remove("WAYLAND_DISPLAY")
        .env_remove("XDG_RUNTIME_DIR")
        .output()
        .unwrap();
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let lock = h.join(".config/hypr/simurvan-hyprlock-theme.conf");
    let still = h.join(".local/state/simurvan/still.png");
    let line = format!("$simurvan_wallpaper = {}\n", still.display());
    let start = std::time::Instant::now();
    loop {
        let text = std::fs::read_to_string(&lock).unwrap();
        if text.contains(&line) {
            break;
        }
        assert!(
            start.elapsed() < std::time::Duration::from_secs(20),
            "the lock screen never named the still:\n{text}"
        );
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let png = std::fs::read(&still).unwrap();
    assert!(png.starts_with(b"\x89PNG"), "a whole PNG");
}

/// A home with two themes of one's own, `big` (with a picture) and
/// `plain` (without: its still is its colour), worn by system.toml; its
/// `bin`, where `nice` does nothing, so an apply starts no still of its
/// own and a test makes it when it means to.
fn two_themes(h: &std::path::Path) -> std::path::PathBuf {
    use std::os::unix::fs::PermissionsExt as _;
    let own = h.join(".config/simurvan/themes");
    for (name, base) in [("big", "#141A17"), ("plain", "#1A1417")] {
        std::fs::create_dir_all(own.join(name).join("wallpapers")).unwrap();
        std::fs::write(
            own.join(name).join("theme.toml"),
            format!(
                "name = \"{name}\"\n\n[seed]\nbase   = \"{base}\"\ntext   = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n"
            ),
        )
        .unwrap();
    }
    image::RgbImage::from_pixel(640, 360, image::Rgb([20, 40, 30]))
        .save_with_format(
            own.join("big/wallpapers/1-big.jpg"),
            image::ImageFormat::Jpeg,
        )
        .unwrap();
    let bin = h.join("bin");
    std::fs::create_dir_all(&bin).unwrap();
    std::fs::write(bin.join("nice"), "#!/bin/sh\nexit 0\n").unwrap();
    std::fs::set_permissions(bin.join("nice"), std::fs::Permissions::from_mode(0o755)).unwrap();
    bin
}

/// Wear `name` by system.toml, as `theme set` leaves it.
fn wear(h: &std::path::Path, name: &str) {
    std::fs::write(
        h.join(".config/simurvan/system.toml"),
        format!("schema_version = 1\n[appearance]\ntheme = \"{name}\"\n"),
    )
    .unwrap();
}

/// Greptile on #486: a still made after an apply is written only while
/// that apply's theme is still the one worn: the lock screen's file is
/// still what it wrote. Here `big` is applied with its still put off,
/// then `plain` is worn; `big`'s still, made late, is never written as
/// the lock screen's still (before, it was written over whatever the
/// switch to `plain` had made, and the lock screen showed the theme worn
/// before).
#[test]
fn a_still_made_for_a_theme_no_longer_worn_is_not_written() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    let bin = two_themes(h);
    wear(h, "big");
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    wear(h, "plain");
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let state = h.join(".local/state/simurvan");
    let o = simurvan_home(
        h,
        &bin,
        false,
        &[
            "theme",
            "still",
            "--quiet",
            "--after-apply",
            "--theme",
            "big",
        ],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let stamp = std::fs::read_to_string(state.join("still.json")).unwrap_or_default();
    assert!(
        !stamp.contains("\"theme\":\"big\""),
        "big's still was written after plain was worn: {stamp}"
    );
    assert!(
        !std::fs::read_to_string(h.join(".config/hypr/simurvan-hyprlock-theme.conf"))
            .unwrap()
            .contains("big"),
        "plain's lock screen"
    );
}

/// Greptile on #486: `theme apply --theme big` wears `big` while
/// system.toml says `plain`; the still made after it is `big`'s, and the
/// lock screen names it once made (before, the job after the apply was
/// told no theme, made the saved one's still, and the lock screen kept
/// naming `big`'s picture).
#[test]
fn a_theme_applied_by_name_gets_its_own_still() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    two_themes(h);
    wear(h, "plain");
    let o = simurvan_home(
        h,
        std::path::Path::new("/usr/bin:/bin"),
        false,
        &["theme", "apply", "--theme", "big"],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let lock = h.join(".config/hypr/simurvan-hyprlock-theme.conf");
    let state = h.join(".local/state/simurvan");
    let line = format!(
        "$simurvan_wallpaper = {}\n",
        state.join("still.png").display()
    );
    let start = std::time::Instant::now();
    loop {
        let text = std::fs::read_to_string(&lock).unwrap();
        if text.contains(&line) {
            break;
        }
        assert!(
            start.elapsed() < std::time::Duration::from_secs(20),
            "the lock screen never named big's still:\n{text}"
        );
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
    let stamp = std::fs::read_to_string(state.join("still.json")).unwrap();
    assert!(stamp.contains("\"theme\":\"big\""), "{stamp}");
}

/// Greptile on #486: a theme that keeps its name but changes its picture
/// has its still put off; until it is made the lock screen names the new
/// picture, never the still made from the old one (before, the still was
/// taken by its theme's name alone).
#[test]
fn a_changed_picture_is_never_shown_as_the_old_still() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    let bin = two_themes(h);
    wear(h, "big");
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let still_args = [
        "theme",
        "still",
        "--quiet",
        "--after-apply",
        "--theme",
        "big",
    ];
    let o = simurvan_home(h, &bin, false, &still_args);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let lock = h.join(".config/hypr/simurvan-hyprlock-theme.conf");
    let still = h.join(".local/state/simurvan/still.png");
    let line = format!("$simurvan_wallpaper = {}\n", still.display());
    assert!(std::fs::read_to_string(&lock).unwrap().contains(&line));
    // A new picture under the same name, a moment later.
    std::thread::sleep(std::time::Duration::from_millis(20));
    image::RgbImage::from_pixel(640, 360, image::Rgb([200, 30, 30]))
        .save_with_format(
            h.join(".config/simurvan/themes/big/wallpapers/1-big.jpg"),
            image::ImageFormat::Jpeg,
        )
        .unwrap();
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = std::fs::read_to_string(&lock).unwrap();
    assert!(!text.contains(&line), "the old still was named:\n{text}");
    let o = simurvan_home(h, &bin, false, &still_args);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(std::fs::read_to_string(&lock).unwrap().contains(&line));
    let img = image::open(&still).unwrap().to_rgb8();
    let px = img.get_pixel(img.width() / 2, img.height() / 2).0;
    assert!(px[0] > 150 && px[1] < 80, "the new picture's still: {px:?}");
}

/// ADR 0398 fast paths with ADR 0399: a theme that does not read, worn
/// from system.toml with no Appearance choice, is worn lifted, and the
/// still made after the apply is made from the theme as it was worn, so
/// the lock screen's file names it (before, the still was made from the
/// theme unlifted, the file never matched and kept naming the picture).
#[test]
fn a_lifted_theme_s_lock_screen_names_its_still_once_made() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    let faint = h.join(".config/simurvan/themes/faint");
    std::fs::create_dir_all(faint.join("wallpapers")).unwrap();
    std::fs::write(
        faint.join("theme.toml"),
        "name = \"faint\"\n\n[seed]\nbase   = \"#141A17\"\ntext   = \"#E6EEE8\"\naccent = \"#7FD1A0\"\n\n[colors]\nmuted = \"#4A524D\"\n",
    )
    .unwrap();
    image::RgbImage::from_pixel(640, 360, image::Rgb([20, 40, 30]))
        .save_with_format(
            faint.join("wallpapers/1-faint.jpg"),
            image::ImageFormat::Jpeg,
        )
        .unwrap();
    wear(h, "faint");
    let o = simurvan_home(
        h,
        std::path::Path::new("/usr/bin:/bin"),
        false,
        &["theme", "apply"],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert!(!h.join(".config/simurvan/appearance.json").exists());
    let lock = h.join(".config/hypr/simurvan-hyprlock-theme.conf");
    let worn = std::fs::read_to_string(&lock).unwrap();
    assert!(
        !worn.to_ascii_uppercase().contains("4A524D"),
        "worn lifted:\n{worn}"
    );
    let still = h.join(".local/state/simurvan/still.png");
    let line = format!("$simurvan_wallpaper = {}\n", still.display());
    let start = std::time::Instant::now();
    loop {
        let text = std::fs::read_to_string(&lock).unwrap();
        if text.contains(&line) {
            break;
        }
        assert!(
            start.elapsed() < std::time::Duration::from_secs(20),
            "the lock screen never named the still:\n{text}"
        );
        std::thread::sleep(std::time::Duration::from_millis(50));
    }
}

/// Greptile on #486: once the still is made after an apply, the lock
/// screen's file is written again to name it, and the record of what
/// simurvan wrote with it; the next switch then writes the file as its
/// own, with no backup kept and no changed copy said (before, the record
/// still had the text the apply wrote, and the switch took simurvan's own
/// rewrite for the person's edit).
#[test]
fn the_lock_screen_named_after_an_apply_is_not_taken_for_an_edit() {
    let home = tempfile::tempdir().unwrap();
    let h = home.path();
    let bin = two_themes(h);
    wear(h, "big");
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let lock = h.join(".config/hypr/simurvan-hyprlock-theme.conf");
    let still = h.join(".local/state/simurvan/still.png");
    let line = format!("$simurvan_wallpaper = {}\n", still.display());
    let text = std::fs::read_to_string(&lock).unwrap();
    assert!(!text.contains(&line), "the still was put off:\n{text}");
    // The still made after the apply, as the apply starts it.
    let o = simurvan_home(
        h,
        &bin,
        false,
        &[
            "theme",
            "still",
            "--quiet",
            "--after-apply",
            "--theme",
            "big",
        ],
    );
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = std::fs::read_to_string(&lock).unwrap();
    assert!(
        text.contains(&line),
        "the lock screen names the still:\n{text}"
    );
    wear(h, "plain");
    let o = simurvan_home(h, &bin, false, &["theme", "apply"]);
    let err = String::from_utf8_lossy(&o.stderr);
    assert_eq!(code(&o), 0, "{err}");
    let kept: Vec<_> = std::fs::read_dir(h.join(".config/hypr"))
        .unwrap()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n.contains(".bak"))
        .collect();
    assert!(kept.is_empty(), "kept as if edited: {kept:?}\n{err}");
    assert!(
        !std::fs::read_to_string(&lock).unwrap().contains("big"),
        "plain's lock screen"
    );
}

/// A theme folder as a themes package installs it beside the built-in
/// ones (`/usr/share/simurvan/themes/<name>/`): its theme file and a
/// picture.
fn installed_theme(share: &std::path::Path, name: &str, shown: &str) {
    let dir = share.join(name);
    std::fs::create_dir_all(dir.join("wallpapers")).unwrap();
    std::fs::write(
        dir.join("theme.toml"),
        format!(
            "schema = 1\nname = \"{name}\"\ndisplay_name = \"{shown}\"\ndescription = \"Installed\"\n\n[seed]\nbase = \"#2D353B\"\ntext = \"#EBDEC1\"\naccent = \"#A7C080\"\nmode = \"dark\"\n"
        ),
    )
    .unwrap();
    std::fs::write(dir.join("wallpapers/1-glade.jpg"), b"jpeg").unwrap();
}

/// ADR 0418: `theme remove` of one's own theme of an installed theme's
/// name says the installed one is back, as it says of a built-in's; an
/// installed theme is no theme of one's own to remove.
#[test]
fn theme_remove_says_the_installed_theme_of_its_name_is_back() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    let share = config.join("share/simurvan/themes");
    installed_theme(&share, "everforest", "Everforest");
    installed_theme(&share, "tokyo-night", "Tokyo Night");
    installed_theme(&config.join("simurvan/themes"), "everforest", "Mine");
    let remove = |name: &str| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(["theme", "remove", name])
            .env("XDG_CONFIG_HOME", config)
            .env("XDG_STATE_HOME", config.join(".state"))
            .env("SIMURVAN_SHARE_THEMES", &share)
            .output()
            .expect("run simurvan")
    };
    let o = remove("everforest");
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    assert_eq!(
        String::from_utf8_lossy(&o.stdout),
        "removed your everforest; the installed one of its name is back\n"
    );
    assert!(share.join("everforest/theme.toml").is_file());
    let o = remove("tokyo-night");
    assert_eq!(code(&o), 2);
    assert_eq!(
        String::from_utf8_lossy(&o.stderr),
        "error: tokyo-night is an installed theme; only your own can be removed\n"
    );
}

/// ADR 0418, Greptile on #512: `config check` takes an installed theme
/// only when it reads, as `theme list` and wearing it do; one whose file
/// does not read is an error, not a default quietly worn instead.
#[test]
fn config_check_takes_an_installed_theme_only_when_it_reads() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    let share = config.join("share/simurvan/themes");
    installed_theme(&share, "everforest", "Everforest");
    std::fs::create_dir_all(share.join("broken")).unwrap();
    std::fs::write(share.join("broken/theme.toml"), "schema = 1\nname = \n").unwrap();
    let check = |theme: &str| {
        let file = config.join(format!("{theme}.toml"));
        std::fs::write(
            &file,
            format!("schema_version = 1\n[appearance]\ntheme = \"{theme}\"\n"),
        )
        .unwrap();
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(["config", "check", "--file", file.to_str().unwrap()])
            .env("XDG_CONFIG_HOME", config)
            .env("XDG_STATE_HOME", config.join(".state"))
            .env("SIMURVAN_SHARE_THEMES", &share)
            .output()
            .expect("run simurvan")
    };
    let o = check("everforest");
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let o = check("broken");
    assert_eq!(code(&o), 1, "a broken installed theme passed");
    assert!(
        String::from_utf8_lossy(&o.stdout).contains("appearance.theme"),
        "{}",
        String::from_utf8_lossy(&o.stdout)
    );
}

/// ADR 0418 (Saman on his machine, 2027-01-01): a theme a package installs
/// beside the built-in ones, Everforest and the rest of simurvan-themes,
/// is in the switcher's list after the built-in ones and before one's own,
/// is no theme of one's own, and is worn like any other. A built-in's own
/// installed folder is still that built-in, listed once; an installed
/// theme that does not read is left out of the list and said on stderr,
/// never costing the room the others.
#[test]
fn every_installed_theme_is_in_the_list_and_can_be_worn() {
    let home = tempfile::tempdir().unwrap();
    let config = home.path();
    let share = config.join("share/simurvan/themes");
    installed_theme(&share, "everforest", "Everforest");
    installed_theme(&share, "tokyo-night", "Tokyo Night");
    installed_theme(&share, "night", "Night");
    std::fs::create_dir_all(share.join("broken")).unwrap();
    std::fs::write(share.join("broken/theme.toml"), "schema = 1\nname = \n").unwrap();
    let mine = simurvan_in(config, &["theme", "new", "forest-night", "--from", "night"]);
    assert_eq!(code(&mine), 0, "{}", String::from_utf8_lossy(&mine.stderr));
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_simurvan"))
            .args(args)
            .env("XDG_CONFIG_HOME", config)
            .env("XDG_STATE_HOME", config.join(".state"))
            .env("SIMURVAN_SHARE_THEMES", &share)
            .output()
            .expect("run simurvan")
    };

    let o = run(&["theme", "list", "--json"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let v: serde_json::Value = serde_json::from_slice(&o.stdout).expect("json");
    let list = v.as_array().expect("a list");
    let names: Vec<&str> = list.iter().map(|t| t["name"].as_str().unwrap()).collect();
    assert_eq!(
        names,
        [
            "night",
            "porcelain",
            "lapis",
            "soar",
            "calm",
            "sunrise",
            "lagoon",
            "valley",
            "dawn",
            "sunset",
            "everforest",
            "tokyo-night",
            "forest-night"
        ]
    );
    let everforest = list.iter().find(|t| t["name"] == "everforest").unwrap();
    assert_eq!(everforest["display_name"], "Everforest");
    assert_eq!(everforest["own"], false);
    assert_eq!(
        everforest["wallpaper"],
        share
            .join("everforest/wallpapers/1-glade.jpg")
            .display()
            .to_string()
    );
    assert!(everforest["stamp"].as_str().is_some_and(|s| s.len() == 16));
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(err.contains("broken"), "the broken one is said: {err}");

    let o = run(&["theme", "list"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let text = String::from_utf8_lossy(&o.stdout);
    assert!(text.contains("everforest\tDark\tEverforest\n"), "{text}");
    assert!(text.contains("tokyo-night\tDark\tTokyo Night\n"), "{text}");

    let o = run(&["theme", "render", "quickshell", "--theme", "everforest"]);
    assert_eq!(code(&o), 0, "{}", String::from_utf8_lossy(&o.stderr));
    let o = run(&["theme", "check", "everforest"]);
    assert_ne!(
        code(&o),
        2,
        "a known theme: {}",
        String::from_utf8_lossy(&o.stderr)
    );
}
