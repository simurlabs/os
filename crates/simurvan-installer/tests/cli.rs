//! The installer's command line as build scripts and pipes use it.
#![allow(clippy::expect_used)]

use std::process::{Command, Output, Stdio};

/// Runs `simurvan-installer` with a stdout whose reader is already gone, as
/// `simurvan-installer --table-packages x86_64 | head -1` leaves it once
/// `head` exits. Rust ignores SIGPIPE, so the write fails with EPIPE.
fn to_closed_stdout(args: &[&str]) -> Output {
    let (reader, writer) = std::io::pipe().expect("pipe");
    drop(reader);
    Command::new(env!("CARGO_BIN_EXE_simurvan-installer"))
        .args(args)
        .stdin(Stdio::null())
        .stdout(writer)
        .output()
        .expect("run simurvan-installer")
}

/// Audit RC-17: `println!` panicked (exit 101) on a reader that went away.
/// Every product a build script pipes now finishes with its own exit.
#[test]
fn a_reader_that_goes_away_never_makes_the_installer_panic() {
    for args in [
        &["--table-packages", "x86_64"][..],
        &["--root-image-layout"][..],
        &["--help"][..],
    ] {
        let o = to_closed_stdout(args);
        let err = String::from_utf8_lossy(&o.stderr);
        assert!(!err.contains("panicked"), "{args:?}: {err}");
        assert_eq!(o.status.code(), Some(0), "{args:?}: {err}");
    }
}

/// Audit RC-17: a product that cannot be written whole (a full disk behind
/// a redirect) is a failure in words, never a panic and never a success.
#[test]
fn a_product_that_cannot_be_written_fails_in_words() {
    let full = std::fs::OpenOptions::new()
        .write(true)
        .open("/dev/full")
        .expect("/dev/full");
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan-installer"))
        .args(["--table-packages", "x86_64"])
        .stdin(Stdio::null())
        .stdout(full)
        .output()
        .expect("run simurvan-installer");
    let err = String::from_utf8_lossy(&o.stderr);
    assert!(!err.contains("panicked"), "{err}");
    assert_eq!(o.status.code(), Some(1), "{err}");
    assert!(err.contains("could not write the output"), "{err}");
}

/// Audit RX-IN-12: `eprintln!` panicked (exit 101) when stderr could not
/// be written (closed, its reader gone). A refusal says its exit status
/// all the same.
#[test]
fn a_stderr_that_cannot_be_written_never_makes_the_installer_panic() {
    let (reader, writer) = std::io::pipe().expect("pipe");
    drop(reader);
    let o = Command::new(env!("CARGO_BIN_EXE_simurvan-installer"))
        .arg("--no-such-option")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(writer)
        .output()
        .expect("run simurvan-installer");
    assert_eq!(o.status.code(), Some(1), "{o:?}");
}
