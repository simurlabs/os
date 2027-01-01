//! A theme's still pictures in PNG and WebP beside JPEG (ADR 0421).
//!
//! A JPEG is taken as it always was: by its name and its size. A PNG or a
//! WebP is read as far as its header (never decoded here) and must be the
//! kind its ending says, one picture (no APNG, no animated WebP) and at
//! most [`MAX_SIDE`] pixels a side and [`MAX_PIXELS`] in all, so the shell,
//! the lock screen's still and the wallpaper changer never decode a bomb.

use std::io::Read as _;
use std::path::Path;

/// The endings a still picture may have, in lowercase, as its file name
/// carries them (ADR 0283, 0421).
pub const ENDINGS: [&str; 3] = ["jpg", "png", "webp"];

/// The most pixels a PNG or WebP still may have on a side.
pub const MAX_SIDE: u32 = 16_384;

/// The most pixels a PNG or WebP still may have in all: a little over
/// 8K by 8K, about 256 MiB once decoded as RGBA.
pub const MAX_PIXELS: u64 = 64 * 1024 * 1024;

/// How much of a file is read to find its header: a PNG's chunks before
/// its first picture data (a colour profile, a camera's notes) fit in it.
pub const HEAD: u64 = 1024 * 1024;

/// Why a PNG or WebP picture is not taken as a theme's still.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum StillError {
    /// Its bytes are not the kind its ending says.
    #[error("not a {0} picture")]
    NotItsKind(&'static str),
    /// It ends before its header does.
    #[error("a {0} picture cut short before its size")]
    CutShort(&'static str),
    /// It moves (APNG or animated WebP); a still is one picture.
    #[error("a moving {0} picture; a still is one picture (a film goes in backgrounds/)")]
    Moving(&'static str),
    /// Larger than a still may be.
    #[error("{w}x{h} pixels, more than a still may have ({MAX_SIDE} a side, {MAX_PIXELS} in all)")]
    TooLarge {
        /// Its width in pixels.
        w: u32,
        /// Its height in pixels.
        h: u32,
    },
    /// No pixels at all.
    #[error("a picture of no pixels")]
    Empty,
    /// The file could not be read.
    #[error("{0}")]
    Read(String),
}

/// The ending of a still's file name, when it has one of [`ENDINGS`]:
/// `1-forest.png` is `("1-forest", "png")`.
#[must_use]
pub fn split(file: &str) -> Option<(&str, &'static str)> {
    ENDINGS.iter().find_map(|e| {
        file.strip_suffix(e)
            .and_then(|s| s.strip_suffix('.'))
            .map(|stem| (stem, *e))
    })
}

/// The size of the PNG or WebP picture whose first bytes are `head`, when
/// it is a still of the kind `ending` says; `None` for a JPEG, which is
/// taken by its name as before.
///
/// # Errors
/// What makes it no still: see [`StillError`].
pub fn check(ending: &str, head: &[u8]) -> Result<Option<(u32, u32)>, StillError> {
    let size = match ending {
        "png" => png(head)?,
        "webp" => webp(head)?,
        _ => return Ok(None),
    };
    fits(size).map(Some)
}

/// [`check`] on the file at `p`, read as far as [`HEAD`] through a handle
/// that follows no link.
///
/// # Errors
/// The file cannot be read, or what [`check`] says.
pub fn check_file(p: &Path) -> Result<Option<(u32, u32)>, StillError> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let ending = p
        .file_name()
        .and_then(|f| f.to_str())
        .and_then(split)
        .map(|(_, e)| e);
    if !matches!(ending, Some("png" | "webp")) {
        return Ok(None);
    }
    let mut head = Vec::new();
    std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(p)
        .and_then(|f| f.take(HEAD).read_to_end(&mut head))
        .map_err(|e| StillError::Read(e.to_string()))?;
    check(ending.unwrap_or_default(), &head)
}

fn fits((w, h): (u32, u32)) -> Result<(u32, u32), StillError> {
    if w == 0 || h == 0 {
        return Err(StillError::Empty);
    }
    if w > MAX_SIDE || h > MAX_SIDE || u64::from(w) * u64::from(h) > MAX_PIXELS {
        return Err(StillError::TooLarge { w, h });
    }
    Ok((w, h))
}

fn be32(b: &[u8], at: usize) -> Option<u32> {
    b.get(at..at + 4)
        .and_then(|s| s.try_into().ok())
        .map(u32::from_be_bytes)
}

fn le(b: &[u8], at: usize, n: usize) -> Option<u32> {
    let s = b.get(at..at + n)?;
    Some(
        s.iter()
            .rev()
            .fold(0_u32, |acc, byte| (acc << 8) | u32::from(*byte)),
    )
}

const PNG_SIGNATURE: [u8; 8] = [0x89, b'P', b'N', b'G', 0x0d, 0x0a, 0x1a, 0x0a];

/// A PNG's size from its IHDR; moving when an `acTL` chunk comes before
/// its first `IDAT` (APNG).
fn png(b: &[u8]) -> Result<(u32, u32), StillError> {
    const KIND: &str = "PNG";
    if !b.starts_with(&PNG_SIGNATURE) {
        return Err(if b.len() < PNG_SIGNATURE.len() {
            StillError::CutShort(KIND)
        } else {
            StillError::NotItsKind(KIND)
        });
    }
    // IHDR is the first chunk: length 13, then width and height.
    if b.get(12..16).is_some_and(|t| t != b"IHDR") {
        return Err(StillError::NotItsKind(KIND));
    }
    let (Some(w), Some(h)) = (be32(b, 16), be32(b, 20)) else {
        return Err(StillError::CutShort(KIND));
    };
    let mut at = PNG_SIGNATURE.len();
    loop {
        let (Some(len), Some(kind)) = (be32(b, at), b.get(at + 4..at + 8)) else {
            return Err(StillError::CutShort(KIND));
        };
        match kind {
            b"acTL" => return Err(StillError::Moving(KIND)),
            b"IDAT" | b"IEND" => return Ok((w, h)),
            _ => {}
        }
        // Length, type, data, CRC.
        at = usize::try_from(len)
            .ok()
            .and_then(|l| at.checked_add(12)?.checked_add(l))
            .ok_or(StillError::CutShort(KIND))?;
    }
}

/// A WebP's size from its first chunk: `VP8 ` (lossy), `VP8L` (lossless)
/// or `VP8X` (extended; moving when its animation flag is set).
fn webp(b: &[u8]) -> Result<(u32, u32), StillError> {
    const KIND: &str = "WebP";
    if b.len() < 16 {
        return Err(StillError::CutShort(KIND));
    }
    if &b[0..4] != b"RIFF" || &b[8..12] != b"WEBP" {
        return Err(StillError::NotItsKind(KIND));
    }
    let short = || StillError::CutShort(KIND);
    match &b[12..16] {
        // Lossy: a key frame's start code, then 14-bit width and height.
        b"VP8 " => {
            if b.get(23..26).ok_or_else(short)? != [0x9d, 0x01, 0x2a] {
                return Err(StillError::NotItsKind(KIND));
            }
            let w = le(b, 26, 2).ok_or_else(short)? & 0x3fff;
            let h = le(b, 28, 2).ok_or_else(short)? & 0x3fff;
            Ok((w, h))
        }
        // Lossless: its signature byte, then width-1 and height-1 in 14 bits each.
        b"VP8L" => {
            if *b.get(20).ok_or_else(short)? != 0x2f {
                return Err(StillError::NotItsKind(KIND));
            }
            let bits = le(b, 21, 4).ok_or_else(short)?;
            Ok(((bits & 0x3fff) + 1, ((bits >> 14) & 0x3fff) + 1))
        }
        // Extended: flags, then the canvas's width-1 and height-1 in 24 bits.
        b"VP8X" => {
            let flags = *b.get(20).ok_or_else(short)?;
            if flags & 0x02 != 0 {
                return Err(StillError::Moving(KIND));
            }
            let w = le(b, 24, 3).ok_or_else(short)? + 1;
            let h = le(b, 27, 3).ok_or_else(short)? + 1;
            Ok((w, h))
        }
        _ => Err(StillError::NotItsKind(KIND)),
    }
}

#[cfg(test)]
pub(crate) mod tests {
    #![allow(clippy::unwrap_used)]

    use super::*;

    fn chunk(kind: [u8; 4], data: &[u8]) -> Vec<u8> {
        let mut c = u32::try_from(data.len()).unwrap().to_be_bytes().to_vec();
        c.extend_from_slice(&kind);
        c.extend_from_slice(data);
        c.extend_from_slice(&[0; 4]); // CRC, not read here
        c
    }

    /// A PNG header of `w` by `h`, with `before` chunks between IHDR and IDAT.
    pub(crate) fn png_of(w: u32, h: u32, before: &[(&[u8; 4], &[u8])]) -> Vec<u8> {
        let mut ihdr = w.to_be_bytes().to_vec();
        ihdr.extend_from_slice(&h.to_be_bytes());
        ihdr.extend_from_slice(&[8, 6, 0, 0, 0]);
        let mut b = PNG_SIGNATURE.to_vec();
        b.extend(chunk(*b"IHDR", &ihdr));
        for (k, d) in before {
            b.extend(chunk(**k, d));
        }
        b.extend(chunk(*b"IDAT", &[0; 4]));
        b.extend(chunk(*b"IEND", &[]));
        b
    }

    fn riff(kind: [u8; 4], data: &[u8]) -> Vec<u8> {
        let mut b = b"RIFF".to_vec();
        b.extend_from_slice(&u32::try_from(data.len() + 12).unwrap().to_le_bytes());
        b.extend_from_slice(b"WEBP");
        b.extend_from_slice(&kind);
        b.extend_from_slice(&u32::try_from(data.len()).unwrap().to_le_bytes());
        b.extend_from_slice(data);
        b
    }

    pub(crate) fn webp_lossy(w: u16, h: u16) -> Vec<u8> {
        let mut d = vec![0x10, 0x02, 0x00, 0x9d, 0x01, 0x2a];
        d.extend_from_slice(&w.to_le_bytes());
        d.extend_from_slice(&h.to_le_bytes());
        d.extend_from_slice(&[0; 8]);
        riff(*b"VP8 ", &d)
    }

    fn webp_lossless(w: u32, h: u32) -> Vec<u8> {
        let bits = (w - 1) | ((h - 1) << 14);
        let mut d = vec![0x2f];
        d.extend_from_slice(&bits.to_le_bytes());
        riff(*b"VP8L", &d)
    }

    pub(crate) fn webp_extended(w: u32, h: u32, moving: bool) -> Vec<u8> {
        let mut d = vec![if moving { 0x12 } else { 0x10 }, 0, 0, 0];
        d.extend_from_slice(&(w - 1).to_le_bytes()[..3]);
        d.extend_from_slice(&(h - 1).to_le_bytes()[..3]);
        riff(*b"VP8X", &d)
    }

    /// A JPEG is never read: taken by its name, as before ADR 0421.
    #[test]
    fn a_jpeg_is_taken_as_before_never_read() {
        assert_eq!(check("jpg", b"not even a jpeg"), Ok(None));
        assert_eq!(check("jpg", &[]), Ok(None));
    }

    #[test]
    fn a_png_gives_its_size_and_a_moving_one_is_refused() {
        assert_eq!(
            check("png", &png_of(3840, 2160, &[])),
            Ok(Some((3840, 2160)))
        );
        // A colour profile and notes before the picture data are passed.
        let pre: [(&[u8; 4], &[u8]); 2] = [(b"iCCP", &[1; 300]), (b"tEXt", b"made")];
        assert_eq!(check("png", &png_of(64, 32, &pre)), Ok(Some((64, 32))));
        // APNG: acTL before the first IDAT.
        assert_eq!(
            check("png", &png_of(64, 32, &[(b"acTL", &[0; 8])])),
            Err(StillError::Moving("PNG"))
        );
    }

    #[test]
    fn a_webp_gives_its_size_in_each_of_its_three_forms() {
        assert_eq!(
            check("webp", &webp_lossy(1920, 1080)),
            Ok(Some((1920, 1080)))
        );
        assert_eq!(
            check("webp", &webp_lossless(800, 600)),
            Ok(Some((800, 600)))
        );
        assert_eq!(
            check("webp", &webp_extended(5120, 2880, false)),
            Ok(Some((5120, 2880)))
        );
        assert_eq!(
            check("webp", &webp_extended(64, 64, true)),
            Err(StillError::Moving("WebP"))
        );
    }

    #[test]
    fn a_picture_over_the_caps_or_of_no_pixels_is_refused() {
        assert_eq!(
            check("png", &png_of(MAX_SIDE + 1, 10, &[])),
            Err(StillError::TooLarge {
                w: MAX_SIDE + 1,
                h: 10
            })
        );
        // Each side within, the whole over.
        assert_eq!(
            check("webp", &webp_extended(MAX_SIDE, MAX_SIDE, false)),
            Err(StillError::TooLarge {
                w: MAX_SIDE,
                h: MAX_SIDE
            })
        );
        assert_eq!(check("png", &png_of(0, 10, &[])), Err(StillError::Empty));
        assert_eq!(
            check("png", &png_of(u32::MAX, u32::MAX, &[])),
            Err(StillError::TooLarge {
                w: u32::MAX,
                h: u32::MAX
            })
        );
    }

    #[test]
    fn a_wrong_kind_or_a_cut_file_is_refused_never_a_panic() {
        assert_eq!(
            check("png", &webp_lossy(8, 8)),
            Err(StillError::NotItsKind("PNG"))
        );
        assert_eq!(
            check("webp", &png_of(8, 8, &[])),
            Err(StillError::NotItsKind("WebP"))
        );
        assert_eq!(check("png", b"\x89PN"), Err(StillError::CutShort("PNG")));
        let whole = png_of(8, 8, &[(b"iCCP", &[0; 100])]);
        // Every cut before IDAT's type (its last 20 bytes are IDAT's data
        // and CRC, and IEND) is refused.
        for n in 0..whole.len() - 20 {
            assert!(check("png", &whole[..n]).is_err(), "cut at {n}");
        }
        assert!(check("png", &whole[..whole.len() - 20]).is_ok());
        let w = webp_extended(8, 8, false);
        for n in 0..w.len() {
            assert!(check("webp", &w[..n]).is_err(), "cut at {n}");
        }
        // A chunk length that runs off the end is cut short, not a wrap.
        let mut huge = png_of(8, 8, &[]);
        huge[33..37].copy_from_slice(&u32::MAX.to_be_bytes());
        huge[37..41].copy_from_slice(b"zzzz");
        assert_eq!(check("png", &huge), Err(StillError::CutShort("PNG")));
    }

    #[test]
    fn a_still_name_splits_at_one_of_three_lowercase_endings() {
        assert_eq!(split("1-forest.jpg"), Some(("1-forest", "jpg")));
        assert_eq!(split("1-forest.png"), Some(("1-forest", "png")));
        assert_eq!(split("1-forest.webp"), Some(("1-forest", "webp")));
        for no in [
            "1-forest.jpeg",
            "1-forest.PNG",
            "1-forest.gif",
            "1-forestpng",
            "png",
        ] {
            assert_eq!(split(no), None, "{no}");
        }
    }

    #[test]
    fn a_file_is_read_through_no_link_and_only_png_or_webp() {
        let d = tempfile::tempdir().unwrap();
        std::fs::write(d.path().join("1-a.png"), png_of(10, 20, &[])).unwrap();
        std::fs::write(d.path().join("1-b.webp"), webp_extended(8, 8, true)).unwrap();
        std::fs::write(d.path().join("1-c.jpg"), b"x").unwrap();
        std::os::unix::fs::symlink(d.path().join("1-a.png"), d.path().join("1-l.png")).unwrap();
        assert_eq!(check_file(&d.path().join("1-a.png")), Ok(Some((10, 20))));
        assert_eq!(
            check_file(&d.path().join("1-b.webp")),
            Err(StillError::Moving("WebP"))
        );
        assert_eq!(check_file(&d.path().join("1-c.jpg")), Ok(None));
        assert!(matches!(
            check_file(&d.path().join("1-l.png")),
            Err(StillError::Read(_))
        ));
    }
}
