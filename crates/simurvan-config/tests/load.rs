#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_config::{ConfigError, EXAMPLE, Severity, SystemConfig, load, load_str};
use std::io::Write;
use std::path::Path;

fn p() -> &'static Path {
    Path::new("system.toml")
}

#[test]
fn shipped_example_is_valid_and_warning_free() {
    let loaded = load_str(EXAMPLE, p()).expect("example must load");
    assert_eq!(loaded.warnings.len(), 0, "{:?}", loaded.warnings);
    // Audit RX-CL-2: the first system.toml names no project; the Project
    // Rail showed the example's as if it were the user's own.
    assert_eq!(loaded.config.projects.len(), 0);
}

/// The example's commented project, uncommented, is one valid project that
/// sets only keys something reads (no `not applied yet` warning).
#[test]
fn the_examples_commented_project_loads_as_written() {
    let start = EXAMPLE
        .find("# [[project]]")
        .expect("the example shows a project");
    let uncommented: String = EXAMPLE[start..]
        .lines()
        .map(|l| l.strip_prefix("# ").unwrap_or(l))
        .collect::<Vec<_>>()
        .join("\n");
    let text = format!("{}{uncommented}\n", &EXAMPLE[..start]);
    let loaded = load_str(&text, p()).expect("the uncommented example must load");
    assert_eq!(loaded.warnings.len(), 0, "{:?}", loaded.warnings);
    assert_eq!(loaded.config.projects.len(), 1);
    assert_eq!(loaded.config.projects[0].name, "simurvan");
}

#[test]
fn minimal_config_uses_defaults() {
    let loaded = load_str("schema_version = 1\n", p()).expect("minimal must load");
    let c = loaded.config;
    assert_eq!(c.system.keyboard_layouts, vec!["us".to_string()]);
    assert!(c.update.snapshot_before_update);
    assert_eq!(c.projects.len(), 0);
}

#[test]
fn missing_schema_version_is_a_parse_error() {
    assert!(matches!(load_str("", p()), Err(ConfigError::Parse { .. })));
}

#[test]
fn unknown_keys_are_rejected() {
    let err = load_str("schema_version = 1\n[apearance]\ntheme = \"x\"\n", p());
    assert!(matches!(err, Err(ConfigError::Parse { .. })));
    let err = load_str("schema_version = 1\n[appearance]\nthme = \"x\"\n", p());
    assert!(matches!(err, Err(ConfigError::Parse { .. })));
}

#[test]
fn wrong_schema_version_is_invalid() {
    let err = load_str("schema_version = 2\n", p());
    match err {
        Err(ConfigError::Invalid { diagnostics, .. }) => {
            assert!(diagnostics.iter().any(|d| d.field == "schema_version"));
        }
        other => panic!("expected Invalid, got {other:?}"),
    }
}

#[test]
fn all_errors_are_reported_at_once() {
    let text = r#"
schema_version = 1
[appearance]
font_size = 99
[update]
keep_snapshots = 0
[keybindings.overrides]
"palette.open" = "MOD+Space"
"terminal.open" = "space+mod"
[[project]]
name = "Bad Name"
path = "relative/path"
"#;
    let Err(ConfigError::Invalid { diagnostics, .. }) = load_str(text, p()) else {
        panic!("expected Invalid");
    };
    let fields: Vec<&str> = diagnostics.iter().map(|d| d.field.as_str()).collect();
    for want in [
        "appearance.font_size",
        "update.keep_snapshots",
        "keybindings.overrides.\"terminal.open\"",
        "project[0].name",
        "project[0].path",
    ] {
        assert!(fields.contains(&want), "missing {want} in {fields:?}");
    }
    // Errors are sorted before warnings.
    let first_warning = diagnostics
        .iter()
        .position(|d| d.severity == Severity::Warning);
    let last_error = diagnostics
        .iter()
        .rposition(|d| d.severity == Severity::Error);
    if let (Some(w), Some(e)) = (first_warning, last_error) {
        assert!(e < w);
    }
}

#[test]
fn duplicate_projects_are_errors() {
    let text = r#"
schema_version = 1
[[project]]
name = "a"
path = "/a"
[[project]]
name = "a"
path = "/b"
"#;
    assert!(matches!(
        load_str(text, p()),
        Err(ConfigError::Invalid { .. })
    ));
}

#[test]
fn disabling_snapshots_is_only_a_warning() {
    let text = "schema_version = 1\n[update]\nsnapshot_before_update = false\n";
    let loaded = load_str(text, p()).expect("should load");
    assert_eq!(loaded.warnings.len(), 1);
    assert_eq!(loaded.warnings[0].severity, Severity::Warning);
}

#[test]
fn roundtrip_through_toml_is_lossless() {
    let c = SystemConfig::from_toml_str(EXAMPLE).expect("parse");
    let text = toml::to_string(&c).expect("serialize");
    let back = SystemConfig::from_toml_str(&text).expect("reparse");
    assert_eq!(c, back);
}

#[test]
fn load_reads_from_disk_and_reports_io_errors() {
    let mut f = tempfile::NamedTempFile::new().expect("tmp");
    f.write_all(EXAMPLE.as_bytes()).expect("write");
    assert!(load(f.path()).is_ok());
    assert!(matches!(
        load(Path::new("/nonexistent/simurvan/system.toml")),
        Err(ConfigError::Io { .. })
    ));
}

#[test]
fn bad_project_icon_is_an_error() {
    let text =
        "schema_version = 1\n[[project]]\nname = \"a\"\npath = \"/a\"\nicon = \"Not An Icon\"\n";
    let Err(ConfigError::Invalid { diagnostics, .. }) = load_str(text, p()) else {
        panic!("expected Invalid");
    };
    assert!(diagnostics.iter().any(|d| d.field == "project[0].icon"));
}

#[test]
fn a_theme_that_is_not_built_in_is_an_error() {
    // A typo never silently turns into the default theme (ADR 0064).
    let err = load_str(
        "schema_version = 1\n[appearance]\ntheme = \"lajvrad\"\n",
        p(),
    );
    match err {
        Err(ConfigError::Invalid { diagnostics, .. }) => {
            let d = diagnostics
                .iter()
                .find(|d| d.field == "appearance.theme")
                .expect("an appearance.theme diagnostic");
            assert_eq!(d.severity, Severity::Error);
            for (name, _) in simurvan_theme::BUILTIN {
                assert!(d.message.contains(name), "{name}: {}", d.message);
            }
        }
        other => panic!("expected Invalid, got {other:?}"),
    }
    for (name, _) in simurvan_theme::BUILTIN {
        let ok = load_str(
            &format!("schema_version = 1\n[appearance]\ntheme = \"{name}\"\n"),
            p(),
        );
        assert!(ok.is_ok(), "{name}: {ok:?}");
    }
}
