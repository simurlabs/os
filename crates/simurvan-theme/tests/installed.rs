//! ADR 0418: the themes a package installs beside the built-in ones
//! (`/usr/share/simurvan/themes/<name>/`, simurvan-themes) are themes the
//! system ships: found by name after one's own, listed, and stood behind
//! when one's own of their name does not read.

#![allow(clippy::unwrap_used, clippy::expect_used)]

use std::path::Path;

fn theme(dir: &Path, name: &str, shown: &str) {
    std::fs::create_dir_all(dir.join(name)).unwrap();
    std::fs::write(
        dir.join(name).join("theme.toml"),
        format!(
            "schema = 1\nname = \"{name}\"\ndisplay_name = \"{shown}\"\n\n[seed]\nbase = \"#2D353B\"\ntext = \"#EBDEC1\"\naccent = \"#A7C080\"\nmode = \"dark\"\n"
        ),
    )
    .unwrap();
}

#[test]
fn the_installed_themes_are_the_theme_folders_beside_the_built_in_ones() {
    let share = tempfile::tempdir().unwrap();
    theme(share.path(), "everforest", "Everforest");
    theme(share.path(), "catppuccin", "Catppuccin");
    // A built-in's own installed folder stays that built-in.
    theme(share.path(), "night", "Night");
    // An earlier name of a built-in, a name no theme may have, a folder
    // with no theme file, a file and a hidden copy are no theme.
    theme(share.path(), "shab", "Shab");
    theme(share.path(), "Forest Night", "Forest Night");
    theme(share.path(), ".install-nord", "Nord");
    std::fs::create_dir_all(share.path().join("empty")).unwrap();
    std::fs::write(share.path().join("README.md"), "themes\n").unwrap();
    assert_eq!(
        simurvan_theme::installed_names_in(share.path()),
        ["catppuccin", "everforest"]
    );
    assert!(simurvan_theme::is_installed_in(share.path(), "everforest"));
    assert!(!simurvan_theme::is_installed_in(share.path(), "night"));
    assert!(
        simurvan_theme::installed_names_in(&share.path().join("gone")).is_empty(),
        "no folder, no installed theme"
    );
}

#[test]
fn an_installed_theme_is_found_by_name_and_ones_own_wears_over_it() {
    let share = tempfile::tempdir().unwrap();
    let own = tempfile::tempdir().unwrap();
    theme(share.path(), "everforest", "Everforest");
    let r = simurvan_theme::resolve_in(Some(own.path()), Some(share.path()), "everforest")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.name, "everforest");
    assert_eq!(r.theme.display_name, "Everforest");
    assert!(!r.over_builtin);
    assert!(
        simurvan_theme::resolve_in(Some(own.path()), None, "everforest").is_none(),
        "with no installed themes, no such theme"
    );

    theme(own.path(), "everforest", "My Forest");
    let r = simurvan_theme::resolve_in(Some(own.path()), Some(share.path()), "everforest")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "My Forest");
    assert!(r.over_builtin, "one's own wears over the installed one");

    // One's own that does not read: the installed one is worn, and why.
    std::fs::write(
        own.path().join("everforest/theme.toml"),
        "schema = 1\nname =\n",
    )
    .unwrap();
    let r = simurvan_theme::resolve_in(Some(own.path()), Some(share.path()), "everforest")
        .unwrap()
        .unwrap();
    assert_eq!(r.theme.display_name, "Everforest");
    assert!(r.own_error.is_some());
}

#[test]
fn an_installed_theme_that_does_not_read_is_an_error_not_another_theme() {
    let share = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(share.path().join("broken")).unwrap();
    std::fs::write(
        share.path().join("broken/theme.toml"),
        "schema = 1\nname =\n",
    )
    .unwrap();
    assert!(matches!(
        simurvan_theme::resolve_in(None, Some(share.path()), "broken"),
        Some(Err(_))
    ));
    assert!(matches!(
        simurvan_theme::installed_in(share.path(), "broken"),
        Some(Err(_))
    ));
}
