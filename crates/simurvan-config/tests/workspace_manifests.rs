//! The workspace's manifests declare each dependency once (audit RC-23): a
//! crate two members take at the same version is a workspace dependency,
//! so one line moves it for all; no member lists a crate twice (in
//! `[dependencies]` and again in `[dev-dependencies]`, where the first
//! already serves the tests) (ADR 0140).
//!
//! In this crate because it already depends on `toml`.

#![allow(clippy::expect_used, clippy::panic)]

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};

fn root() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../..")
}

fn read(p: &Path) -> toml::Table {
    let text = std::fs::read_to_string(p).expect("the manifest is readable");
    text.parse().expect("the manifest is TOML")
}

/// Every member's manifest, by its directory name.
fn members() -> BTreeMap<String, toml::Table> {
    let ws = read(&root().join("Cargo.toml"));
    let list = ws["workspace"]["members"]
        .as_array()
        .expect("workspace.members is a list");
    list.iter()
        .map(|m| {
            let m = m.as_str().expect("a member is a path");
            (m.to_owned(), read(&root().join(m).join("Cargo.toml")))
        })
        .collect()
}

/// The version a dependency declares by itself (`"0.10"` or
/// `{ version = "0.10", ... }`); `None` for a workspace or path one.
fn own_version(spec: &toml::Value) -> Option<String> {
    match spec {
        toml::Value::String(v) => Some(v.clone()),
        toml::Value::Table(t) => t.get("version").and_then(|v| v.as_str()).map(str::to_owned),
        _ => None,
    }
}

fn table<'a>(manifest: &'a toml::Table, section: &str) -> Vec<(&'a String, &'a toml::Value)> {
    manifest
        .get(section)
        .and_then(toml::Value::as_table)
        .map(|t| t.iter().collect())
        .unwrap_or_default()
}

#[test]
fn a_crate_two_members_take_at_one_version_is_a_workspace_dependency() {
    let mut by_version: BTreeMap<(String, String), Vec<String>> = BTreeMap::new();
    for (member, manifest) in members() {
        for section in ["dependencies", "dev-dependencies"] {
            for (name, spec) in table(&manifest, section) {
                if let Some(v) = own_version(spec) {
                    by_version
                        .entry((name.clone(), v))
                        .or_default()
                        .push(member.clone());
                }
            }
        }
    }
    let repeated: Vec<_> = by_version
        .into_iter()
        .filter(|(_, members)| members.len() > 1)
        .collect();
    assert!(
        repeated.is_empty(),
        "declare these in [workspace.dependencies] and use `.workspace = true`: {repeated:?}"
    );
}

#[test]
fn no_member_lists_a_dependency_again_for_its_tests() {
    let twice: Vec<(String, String)> = members()
        .into_iter()
        .flat_map(|(member, manifest)| {
            let normal: Vec<String> = table(&manifest, "dependencies")
                .into_iter()
                .map(|(n, _)| n.clone())
                .collect();
            table(&manifest, "dev-dependencies")
                .into_iter()
                .filter(|(n, _)| normal.contains(n))
                .map(|(n, _)| (member.clone(), n.clone()))
                .collect::<Vec<_>>()
        })
        .collect();
    assert!(twice.is_empty(), "already a dependency: {twice:?}");
}
