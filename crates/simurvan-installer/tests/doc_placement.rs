//! Each doc comment explains the item it sits on (audit RC-25): rustdoc
//! and a reader take the `///` lines straight above an item as its
//! explanation, so a comment left above the wrong one misleads both.
//!
//! These read the source as text: the items checked here are private or
//! in a binary crate, where rustdoc's output is not built by the tests.

#![allow(clippy::expect_used, clippy::panic)]

use std::path::Path;

/// The doc comment directly above the first line starting with `item`
/// (attributes between the two are skipped), one line per `///` line.
fn doc_of(file: &str, item: &str) -> Vec<String> {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join(file);
    let text = std::fs::read_to_string(&path).expect("the source file is readable");
    let lines: Vec<&str> = text.lines().collect();
    let at = lines
        .iter()
        .position(|l| l.trim_start().starts_with(item))
        .unwrap_or_else(|| panic!("{item} is not in {file}"));
    let mut doc = Vec::new();
    for l in lines[..at].iter().rev().map(|l| l.trim_start()) {
        if l.starts_with("#[") {
            continue;
        }
        let Some(d) = l.strip_prefix("///") else {
            break;
        };
        doc.push(d.trim().to_owned());
    }
    doc.reverse();
    doc
}

fn first_line(file: &str, item: &str) -> String {
    doc_of(file, item).into_iter().next().unwrap_or_default()
}

fn says(file: &str, item: &str, words: &str) -> bool {
    doc_of(file, item).join(" ").contains(words)
}

const TUI: &str = "src/tui.rs";
const DOCTOR: &str = "../simurvan-doctor/src/lib.rs";

#[test]
fn the_doctors_check_order_is_documented_on_run_all_not_on_the_clock() {
    assert!(says(
        DOCTOR,
        "pub fn run_all(",
        "Run every check in a fixed order."
    ));
    assert!(!says(DOCTOR, "fn now_unix(", "Run every check"));
    assert!(says(DOCTOR, "fn now_unix(", "Unix epoch"));
}

#[test]
fn what_is_typed_on_you_is_the_doc_of_the_you_fields_not_of_the_qr_code() {
    assert!(says(TUI, "const YOU:", "What is typed on *You*"));
    assert!(first_line(TUI, "fn qr_rows(").starts_with("`text` as a QR code"));
}

#[test]
fn again_and_what_changed_each_carry_their_own_doc() {
    assert!(first_line(TUI, "pub fn again(").starts_with("R on a stopped install"));
    assert!(!says(
        TUI,
        "pub fn again(",
        "What a stopped install changed"
    ));
    assert!(first_line(TUI, "pub fn what_changed(").starts_with("What a stopped install changed"));
}

#[test]
fn render_all_carries_its_doc_and_errors_section_not_sample_report() {
    assert!(first_line(TUI, "pub fn render_all(").starts_with("Every screen with example data"));
    assert!(says(TUI, "pub fn render_all(", "# Errors"));
    assert!(first_line(TUI, "fn sample_report(").starts_with("The hardware report"));
    assert!(!says(TUI, "fn sample_report(", "# Errors"));
}
