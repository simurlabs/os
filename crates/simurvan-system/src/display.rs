//! The display fallback (ADR 0052): a GPU whose driver could not give the
//! login screen a picture is kept off the display from the next boot, so
//! the firmware's framebuffer (simpledrm) shows the login screen and the
//! desktop, drawn by the CPU (Mesa's llvmpipe).
//!
//! The record, [`RECORD`], is written by `simurvan machine display-fallback`
//! only after the login screen failed at this boot for a display cause
//! ([`Cause`]); it is never a prediction. The `display` state fact
//! (`state.rs`) holds every Limine entry to it: [`PARAM`] while the record
//! wants the fallback, taken out again (only when Simurvan put it there)
//! after `simurvan machine display-retry`. Plain `key<TAB>value` lines.

use crate::{Error, Exec, Machine, io_err};

/// The record of a display fallback.
pub const RECORD: &str = "/var/lib/simurvan/display-fallback";
/// The kernel's own switch for it: no DRM or fbdev driver loads that could
/// displace the firmware's framebuffer; only that framebuffer remains
/// (simpledrm). The kernel's documentation of `nomodeset`.
pub const PARAM: &str = "nomodeset";
const MARK: &str = "# Written by simurvan (ADR 0052): the display fallback.";

/// Why the login screen could not come up on this display.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Cause {
    /// No DRM device and no framebuffer: the GPU's driver took the
    /// firmware's framebuffer and then failed (missing firmware, a device
    /// it refuses), so nothing can be shown at this boot.
    NoDisplay,
    /// Hyprland could not create an OpenGL ES 3.0 context on the GPU
    /// (Intel GMA 900 to 4500, Radeon R300 to R500, `GeForce` 6 and 7).
    GlesBelow3,
}

impl Cause {
    /// The word `login-fallback cause` prints and the record keeps.
    pub fn word(self) -> &'static str {
        match self {
            Self::NoDisplay => "no-display",
            Self::GlesBelow3 => "gles-below-3",
        }
    }

    /// From [`Cause::word`].
    pub fn parse(word: &str) -> Option<Self> {
        match word.trim() {
            "no-display" => Some(Self::NoDisplay),
            "gles-below-3" => Some(Self::GlesBelow3),
            _ => None,
        }
    }

    /// For people: doctor and `simurvan state`.
    pub fn says(self) -> &'static str {
        match self {
            Self::NoDisplay => "the GPU's driver left no picture on the screen",
            Self::GlesBelow3 => "the GPU has no OpenGL ES 3.0, which the desktop needs",
        }
    }
}

/// What the record asks for.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Want {
    /// [`PARAM`] on every entry: the firmware's framebuffer.
    Fallback,
    /// The GPU's driver again (`simurvan machine display-retry`).
    Driver,
}

/// The record, as written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Record {
    pub want: Want,
    pub cause: Cause,
    /// The GPU, as found when the login failed.
    pub gpu: String,
    /// Seconds since the epoch.
    pub since: u64,
    /// Simurvan put [`PARAM`] on the entries (none had it before), so it
    /// may take it out again; an admin's own is never taken out.
    pub added: bool,
}

impl Record {
    pub fn render(&self) -> String {
        format!(
            "{MARK}\n# simurvan machine display-retry tries the GPU's driver again.\nwant\t{}\ncause\t{}\ngpu\t{}\nsince\t{}\nadded\t{}\n",
            match self.want {
                Want::Fallback => "fallback",
                Want::Driver => "driver",
            },
            self.cause.word(),
            self.gpu.replace(['\n', '\t'], " "),
            self.since,
            if self.added { "yes" } else { "no" }
        )
    }

    pub fn parse(text: &str) -> Option<Self> {
        let get = |k: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(k).and_then(|r| r.strip_prefix('\t')))
        };
        Some(Self {
            want: match get("want")? {
                "fallback" => Want::Fallback,
                "driver" => Want::Driver,
                _ => return None,
            },
            cause: Cause::parse(get("cause")?)?,
            gpu: get("gpu").unwrap_or("unknown").to_owned(),
            since: get("since").and_then(|s| s.parse().ok()).unwrap_or(0),
            added: get("added") == Some("yes"),
        })
    }
}

/// The record, when there is one that reads.
pub fn read<E: Exec>(m: &Machine<E>) -> Option<Record> {
    Record::parse(&std::fs::read_to_string(m.path(RECORD)).ok()?)
}

/// Write the record whole and durably, like every other state file
/// ([`crate::write_atomic`]: a temp file of this process, fsync, rename,
/// directory fsync). An update follows the write at once, and a power cut
/// must not leave `nomodeset` on the entries with no record that says why
/// (audit SYS-16).
///
/// # Errors
///
/// When `/var/lib/simurvan` cannot be written.
pub fn write<E: Exec>(m: &Machine<E>, rec: &Record) -> Result<(), Error> {
    crate::write_atomic(&m.path(RECORD), rec.render().as_bytes())
}

/// Remove the record.
///
/// # Errors
///
/// When it is there and cannot be removed.
pub fn remove<E: Exec>(m: &Machine<E>) -> Result<(), Error> {
    let path = m.path(RECORD);
    match std::fs::remove_file(&path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => Err(io_err(&path)(e)),
        _ => Ok(()),
    }
}

/// Whether a command line has [`PARAM`] as a word.
pub fn has_param(cmdline: &str) -> bool {
    cmdline.split_whitespace().any(|w| w == PARAM)
}

/// `cmdline` without [`PARAM`], the rest as it was.
pub fn without_param(cmdline: &str) -> String {
    cmdline
        .split_whitespace()
        .filter(|w| *w != PARAM)
        .collect::<Vec<_>>()
        .join(" ")
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    #[test]
    fn the_record_reads_back_as_written() {
        let r = Record {
            want: Want::Fallback,
            cause: Cause::GlesBelow3,
            gpu: "i915 0x8086:0x2a42".into(),
            since: 1_765_000_000,
            added: true,
        };
        assert_eq!(Record::parse(&r.render()), Some(r.clone()));
        let d = Record {
            want: Want::Driver,
            cause: Cause::NoDisplay,
            added: false,
            ..r
        };
        assert_eq!(Record::parse(&d.render()), Some(d));
        assert_eq!(Record::parse("want\tsomething\ncause\tno-display\n"), None);
        assert_eq!(Record::parse("want\tfallback\ncause\tother\n"), None);
    }

    #[test]
    fn the_record_is_written_through_a_temp_file_of_its_own() {
        // The record goes through `write_atomic` like every other state
        // file (fsync, rename, directory fsync) and its per-process temp
        // name: a fixed temp name left by a crashed or concurrent writer
        // must not stop it (audit SYS-16).
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::fake::Script::default(),
            arch: crate::Arch::X86_64,
        };
        let dir = m.path(RECORD);
        let dir = dir.parent().expect("record has a directory");
        assert!(std::fs::create_dir_all(dir.join(".display-fallback.tmp")).is_ok());
        let r = Record {
            want: Want::Fallback,
            cause: Cause::NoDisplay,
            gpu: "unknown".into(),
            since: 1_765_000_000,
            added: true,
        };
        let wrote = write(&m, &r);
        assert!(wrote.is_ok(), "{wrote:?}");
        assert_eq!(read(&m), Some(r));
        let left: Vec<_> = std::fs::read_dir(dir)
            .expect("record directory")
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| {
                n.contains(".simurvan-")
                    && std::path::Path::new(n)
                        .extension()
                        .is_some_and(|x| x == "tmp")
            })
            .collect();
        assert!(left.is_empty(), "{left:?}");
    }

    #[test]
    fn the_param_is_a_whole_word() {
        assert!(has_param("root=x nomodeset quiet"));
        assert!(!has_param("root=x i915.nomodeset=1 nomodesetx"));
        assert_eq!(without_param("a nomodeset b  nomodeset"), "a b");
        for c in [Cause::NoDisplay, Cause::GlesBelow3] {
            assert_eq!(Cause::parse(c.word()), Some(c));
        }
    }
}
