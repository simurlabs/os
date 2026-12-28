//! The login screen's accent record (ADR 0358).
//!
//! The login screen runs as the user `greeter`, which cannot read a home.
//! What it takes of a person's theme is this one tiny record, written by
//! root through the narrow pkexec helper `bin/greeter-accent` into a
//! root-owned directory ([`DIR`]): two colours, `#RRGGBB`, in one fixed
//! line, and nothing else (no names, no paths, no pictures).
//!
//! - `accent`: the Simurgh, the password's dots and hairline. Kept only
//!   when it reaches [`MIN_MARK_CONTRAST`] on the login screen's night
//!   ([`NIGHT`]); otherwise the record is saffron and gilt, today's look.
//! - `light`: the accent's light (a password shown, the held bird), the
//!   accent lifted toward white until it reaches [`MIN_LIGHT_CONTRAST`].
//!
//! The record is written whole or not at all (a temporary file in the same
//! directory, renamed over the old one), 0644 in a 0755 directory that
//! nobody else may write; a link in its place is replaced, never followed.

use crate::Rgb;
use std::io::{self, Write as _};
use std::os::unix::fs::{DirBuilderExt, MetadataExt, OpenOptionsExt, PermissionsExt};
use std::path::Path;

/// Where the record lives: root's, apart from the greeter's own
/// `/var/lib/simurvan/greeter` (which the greeter may write).
pub const DIR: &str = "/var/lib/simurvan/greeter-accent";
/// The record's file in [`DIR`].
pub const FILE: &str = "accent.json";
/// The login screen's night (shell/greeter/Zafaran.js `night`).
pub const NIGHT: Rgb = Rgb(0x1A, 0x1D, 0x24);
/// The boot screen's saffron (Zafaran.js `saffron`): the fallback accent.
pub const SAFFRON: Rgb = Rgb(0xD9, 0xB6, 0x6C);
/// Saffron's light (Zafaran.js `gilt`): the fallback light.
pub const GILT: Rgb = Rgb(0xF0, 0xD7, 0x9C);
/// WCAG 2.x non-text contrast: the Simurgh and the field's line on the night.
pub const MIN_MARK_CONTRAST: f64 = 3.0;
/// WCAG 2.x AAA text contrast: a password shown, in the light, on the night.
pub const MIN_LIGHT_CONTRAST: f64 = 7.0;
/// The largest record read or written.
pub const MAX_BYTES: usize = 128;

/// The colours the login screen wears.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Record {
    pub accent: Rgb,
    pub light: Rgb,
    /// The accent asked for failed the contrast guard: saffron instead.
    pub fallback: bool,
}

/// `a` mixed toward `b` by `t` (0..=1), rounded.
fn mix(a: Rgb, b: Rgb, t: f64) -> Rgb {
    let ch = |x: u8, y: u8| {
        let v = f64::from(x) + (f64::from(y) - f64::from(x)) * t;
        // Clamped to 0..=255 before the cast.
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let out = v.round().clamp(0.0, 255.0) as u8;
        out
    };
    Rgb(ch(a.0, b.0), ch(a.1, b.1), ch(a.2, b.2))
}

/// The accent's light: lifted toward white from 35 % (about as far as gilt
/// is from saffron) in steps of 5 % until it reads at
/// [`MIN_LIGHT_CONTRAST`] on the night; white reads at about 17:1, so it
/// always ends. Saffron's light is gilt itself.
pub fn light_of(accent: Rgb) -> Rgb {
    if accent == SAFFRON {
        return GILT;
    }
    let white = Rgb(0xFF, 0xFF, 0xFF);
    (7..=20)
        .map(|step| mix(accent, white, f64::from(step) * 0.05))
        .find(|c| c.contrast(NIGHT) >= MIN_LIGHT_CONTRAST)
        .unwrap_or(white)
}

/// The record for a theme's `accent`: kept when it reads on the night,
/// otherwise saffron and gilt.
pub fn record(accent: Rgb) -> Record {
    if accent.contrast(NIGHT) >= MIN_MARK_CONTRAST {
        Record {
            accent,
            light: light_of(accent),
            fallback: false,
        }
    } else {
        Record {
            accent: SAFFRON,
            light: GILT,
            fallback: true,
        }
    }
}

/// The record's one line, exactly as written and as the greeter reads it.
pub fn to_json(r: &Record) -> String {
    format!(
        "{{\"version\":1,\"accent\":\"{}\",\"light\":\"{}\"}}\n",
        r.accent, r.light
    )
}

/// An uppercase `#RRGGBB` (the record's own form) at the start of `s`.
fn strict_hex(s: &str) -> Option<Rgb> {
    let b = s.as_bytes();
    (b.len() == 7
        && b[0] == b'#'
        && b[1..]
            .iter()
            .all(|c| c.is_ascii_digit() || (b'A'..=b'F').contains(c)))
    .then(|| s.parse().ok())
    .flatten()
}

/// The record in `bytes`, only in its exact written form (one line, the
/// fixed keys in order, uppercase hex) and only with colours the guard
/// allows; anything else is `None` and the login screen keeps saffron.
pub fn parse(bytes: &[u8]) -> Option<Record> {
    if bytes.len() > MAX_BYTES {
        return None;
    }
    let s = std::str::from_utf8(bytes).ok()?;
    let body = s.strip_suffix('\n').unwrap_or(s);
    let rest = body.strip_prefix("{\"version\":1,\"accent\":\"")?;
    let (accent, rest) = rest.split_at_checked(7)?;
    let light = rest.strip_prefix("\",\"light\":\"")?;
    let light = light.strip_suffix("\"}")?;
    let (accent, light) = (strict_hex(accent)?, strict_hex(light)?);
    let saffron = accent == SAFFRON && light == GILT;
    let readable =
        accent.contrast(NIGHT) >= MIN_MARK_CONTRAST && light.contrast(NIGHT) >= MIN_LIGHT_CONTRAST;
    // A written record does not say why it is saffron: `fallback` is false.
    (saffron || readable).then_some(Record {
        accent,
        light,
        fallback: false,
    })
}

/// A command line's colour: `#RRGGBB`, either case, nothing around it.
pub fn parse_arg(s: &str) -> Option<Rgb> {
    let b = s.as_bytes();
    (b.len() == 7 && b[0] == b'#' && b[1..].iter().all(u8::is_ascii_hexdigit))
        .then(|| s.parse().ok())
        .flatten()
}

/// `dir`, made 0755 when it is not there; refused when it is a link, not a
/// directory, or writable by group or others. Returns its owner's uid.
fn checked_dir(dir: &Path) -> io::Result<u32> {
    match std::fs::symlink_metadata(dir) {
        Err(e) if e.kind() == io::ErrorKind::NotFound => {
            std::fs::DirBuilder::new().mode(0o755).create(dir)?;
            // The umask may have taken bits off; 0755 exactly.
            std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o755))?;
        }
        Err(e) => return Err(e),
        Ok(_) => {}
    }
    let m = std::fs::symlink_metadata(dir)?;
    let refuse = |why: &str| {
        Err(io::Error::new(
            io::ErrorKind::PermissionDenied,
            format!("{}: {why}", dir.display()),
        ))
    };
    if !m.file_type().is_dir() {
        return refuse("not a directory (a link is never followed)");
    }
    if m.mode() & 0o022 != 0 {
        return refuse("writable by others than its owner");
    }
    Ok(m.uid())
}

/// Writes the record for `accent` into `dir` ([`DIR`] for the login
/// screen) whole or not at all, 0644, and returns it.
///
/// # Errors
///
/// When `dir` is a link, not a directory, writable by others or not the
/// writer's own, or the record cannot be written and renamed into place.
pub fn write(dir: &Path, accent: Rgb) -> io::Result<Record> {
    let owner = checked_dir(dir)?;
    let r = record(accent);
    let text = to_json(&r);
    let tmp = dir.join(format!(".{FILE}.{}", std::process::id()));
    // A stale temporary of a dead helper with this pid: gone first.
    match std::fs::remove_file(&tmp) {
        Err(e) if e.kind() != io::ErrorKind::NotFound => return Err(e),
        _ => {}
    }
    let done = (|| {
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o644)
            .custom_flags(libc::O_NOFOLLOW | libc::O_CLOEXEC)
            .open(&tmp)?;
        // The directory is the writer's own (root's for the login screen):
        // a directory of someone else's is never written into.
        if f.metadata()?.uid() != owner {
            return Err(io::Error::new(
                io::ErrorKind::PermissionDenied,
                format!("{}: not the writer's own directory", dir.display()),
            ));
        }
        f.set_permissions(std::fs::Permissions::from_mode(0o644))?;
        f.write_all(text.as_bytes())?;
        f.sync_all()?;
        std::fs::rename(&tmp, dir.join(FILE))?;
        std::fs::File::open(dir)?.sync_all()
    })();
    if let Err(e) = done {
        let _ = std::fs::remove_file(&tmp);
        return Err(e);
    }
    Ok(r)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn mix_ends() {
        assert_eq!(mix(NIGHT, SAFFRON, 0.0), NIGHT);
        assert_eq!(mix(NIGHT, SAFFRON, 1.0), SAFFRON);
    }

    #[test]
    fn every_kept_accent_has_a_readable_light() {
        for r in (0..=255u8).step_by(17) {
            for g in (0..=255u8).step_by(17) {
                for b in (0..=255u8).step_by(51) {
                    let rec = record(Rgb(r, g, b));
                    assert!(rec.accent.contrast(NIGHT) >= MIN_MARK_CONTRAST);
                    assert!(rec.light.contrast(NIGHT) >= MIN_LIGHT_CONTRAST);
                    assert_eq!(
                        parse(to_json(&rec).as_bytes()).map(|p| p.accent),
                        Some(rec.accent)
                    );
                }
            }
        }
    }
}
