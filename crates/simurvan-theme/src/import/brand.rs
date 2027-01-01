//! Pictures that are another desktop's brand (ADR 0420): its name or its
//! wordmark drawn as a wallpaper. Many community themes carry one; an
//! imported theme leaves each out of its pictures, whole and unchanged
//! (a theme's art is never edited), and says so in its report as
//! [`WHY`]. A theme left with no picture wears its palette's own
//! background, as any theme without pictures does.
//!
//! Three checks, none of them on the network and none reading text in a
//! picture:
//! - [`named`]: the file's name carries the brand's name (kept as hex
//!   here, so the name is written nowhere in the tree);
//! - [`Marks::matches`] by SHA-256: a byte copy of a known brand file,
//!   under any name (pictures and films);
//! - [`Marks::matches`] by [`Hash`]: a still whose middle band reads like
//!   a known wordmark picture after being resized, recompressed or
//!   recoloured, light on dark or dark on light.
//!
//! The known hashes are [`MARKS`] (`brand-marks.txt`): hashes only, never
//! the pictures, from the survey of the catalog of 2027-01-02.

use std::collections::BTreeSet;
use std::sync::OnceLock;

/// What the report says of a picture left out here.
pub const WHY: &str = "brand wallpaper";

/// What the report says of a theme's preview left out because a picture
/// of the same theme was left out as [`WHY`]: a preview is a picture of
/// the desktop, so it would show that wallpaper. The switcher then shows
/// the theme's own picture instead, as for a theme of Simurvan's, which
/// ships no preview (ADR 0404).
pub const PREVIEW_WHY: &str = "a preview of a brand wallpaper left out";

/// The brand's name, lowercase, as hex.
const NAME_HEX: &str = "6f6d6172636879";

/// The known brand files' hashes, one per line: `dhash <96 hex>` or
/// `sha256 <64 hex>`; `#` starts a comment.
pub const MARKS: &str = include_str!("brand-marks.txt");

/// Columns and rows of the band's grid: 24 steps across 8 rows, each way.
const COLS: usize = 25;
const ROWS: usize = 8;
/// Bits in one direction of a [`Hash`].
pub const BITS: usize = (COLS - 1) * ROWS;
/// Two cells differ only past this (luma times 1000: about two grey
/// levels), so a flat background stays flat through JPEG noise.
const STEP: u32 = 2000;
/// The most differing bits (of `2 * BITS`) a still may have from a known
/// wordmark picture and still be it. Over the survey, copies came within
/// 17 and every other picture stayed beyond 95; a picture of flat colour
/// is as far as a mark has bits, and every mark has more than 120.
pub const MAX_DISTANCE: u32 = 44;

fn name() -> String {
    (0..NAME_HEX.len() / 2)
        .filter_map(|i| u8::from_str_radix(NAME_HEX.get(2 * i..2 * i + 2)?, 16).ok())
        .map(char::from)
        .collect()
}

/// Whether the file name of `path` (not its folders) carries the brand's
/// name, in any case.
#[must_use]
pub fn named(path: &str) -> bool {
    let file = path.rsplit('/').next().unwrap_or(path);
    file.to_ascii_lowercase().contains(&name())
}

/// A still's band hash: where, along each row of the middle band (x 25 to
/// 75 %, y 38 to 62 %), the next cell is lighter (`up`) and darker
/// (`down`). A copy in other colours keeps the bits; a copy inverted swaps
/// the two.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hash {
    pub up: [u64; 3],
    pub down: [u64; 3],
}

fn set(words: &mut [u64; 3], i: usize) {
    if let Some(w) = words.get_mut(i / 64) {
        *w |= 1 << (63 - i % 64);
    }
}

fn ones(a: &[u64; 3], b: &[u64; 3]) -> u32 {
    a.iter().zip(b).map(|(x, y)| (x ^ y).count_ones()).sum()
}

impl Hash {
    /// The hash of an RGB picture, 3 bytes a pixel, row by row; `None`
    /// when it is too small to tell or `rgb` is not its size.
    #[must_use]
    pub fn of_rgb(width: usize, height: usize, rgb: &[u8]) -> Option<Self> {
        if width < 4 * COLS || height < 4 * ROWS || rgb.len() != width * height * 3 {
            return None;
        }
        let luma = |x: usize, y: usize| -> u32 {
            let i = (y * width + x) * 3;
            match rgb.get(i..i + 3) {
                Some([r, g, b]) => 299 * u32::from(*r) + 587 * u32::from(*g) + 114 * u32::from(*b),
                _ => 0,
            }
        };
        let (x0, x1) = (width * 25 / 100, width * 75 / 100);
        let (y0, y1) = (height * 38 / 100, height * 62 / 100);
        let mut cells = [[0u32; COLS]; ROWS];
        for (r, row) in cells.iter_mut().enumerate() {
            let (ya, yb) = (y0 + (y1 - y0) * r / ROWS, y0 + (y1 - y0) * (r + 1) / ROWS);
            for (c, cell) in row.iter_mut().enumerate() {
                let (xa, xb) = (x0 + (x1 - x0) * c / COLS, x0 + (x1 - x0) * (c + 1) / COLS);
                // At most 16 by 16 samples a cell: the same points the
                // survey's hashes were made from.
                let (sx, sy) = (((xb - xa) / 16).max(1), ((yb - ya) / 16).max(1));
                let (mut sum, mut n) = (0u64, 0u64);
                for y in (ya..yb).step_by(sy) {
                    for x in (xa..xb).step_by(sx) {
                        sum += u64::from(luma(x, y));
                        n += 1;
                    }
                }
                *cell = u32::try_from(sum / n.max(1)).unwrap_or(u32::MAX);
            }
        }
        let mut h = Self {
            up: [0; 3],
            down: [0; 3],
        };
        for (r, row) in cells.iter().enumerate() {
            for c in 0..COLS - 1 {
                let i = r * (COLS - 1) + c;
                if row[c] + STEP < row[c + 1] {
                    set(&mut h.up, i);
                }
                if row[c + 1] + STEP < row[c] {
                    set(&mut h.down, i);
                }
            }
        }
        Some(h)
    }

    /// Bits differing from `mark`, as it is or inverted, whichever is fewer.
    #[must_use]
    pub fn distance(&self, mark: &Self) -> u32 {
        let same = ones(&self.up, &mark.up) + ones(&self.down, &mark.down);
        let inverted = ones(&self.down, &mark.up) + ones(&self.up, &mark.down);
        same.min(inverted)
    }

    /// Its hex form, as `brand-marks.txt` writes it: `up` then `down`.
    #[must_use]
    pub fn to_hex(&self) -> String {
        self.up
            .iter()
            .chain(&self.down)
            .fold(String::with_capacity(96), |mut s, w| {
                use std::fmt::Write as _;
                let _ = write!(s, "{w:016x}");
                s
            })
    }

    /// Reads [`Hash::to_hex`]'s form.
    #[must_use]
    pub fn from_hex(s: &str) -> Option<Self> {
        if s.len() != 96 || !s.bytes().all(|b| b.is_ascii_hexdigit()) {
            return None;
        }
        let word = |i: usize| u64::from_str_radix(s.get(16 * i..16 * i + 16)?, 16).ok();
        Some(Self {
            up: [word(0)?, word(1)?, word(2)?],
            down: [word(3)?, word(4)?, word(5)?],
        })
    }
}

/// Known brand files: their SHA-256 sums and their wordmarks' hashes.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Marks {
    pub sha256: BTreeSet<String>,
    pub hashes: Vec<Hash>,
}

impl Marks {
    /// Reads `brand-marks.txt`'s form; `None` on a line it does not know,
    /// so a broken list fails its test rather than checking less.
    #[must_use]
    pub fn parse(text: &str) -> Option<Self> {
        let mut m = Self::default();
        for line in text.lines().map(str::trim) {
            if line.is_empty() || line.starts_with('#') {
                continue;
            }
            match line.split_once(' ')? {
                ("sha256", h) if h.len() == 64 && h.bytes().all(|b| b.is_ascii_hexdigit()) => {
                    m.sha256.insert(h.to_ascii_lowercase());
                }
                ("dhash", h) => m.hashes.push(Hash::from_hex(h)?),
                _ => return None,
            }
        }
        Some(m)
    }

    /// The marks Simurvan ships ([`MARKS`]).
    #[must_use]
    pub fn known() -> &'static Self {
        static KNOWN: OnceLock<Marks> = OnceLock::new();
        KNOWN.get_or_init(|| Self::parse(MARKS).unwrap_or_default())
    }

    /// Whether a file of sum `sha256` (lowercase hex) and, for a still
    /// that decoded, band hash `hash` is a known brand file.
    #[must_use]
    pub fn matches(&self, sha256: &str, hash: Option<&Hash>) -> bool {
        self.sha256.contains(sha256)
            || hash.is_some_and(|h| self.hashes.iter().any(|m| h.distance(m) <= MAX_DISTANCE))
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::unwrap_used)]
    use super::*;

    /// A synthetic wordmark: bars across the middle of a flat picture.
    fn mark(w: usize, h: usize, bg: [u8; 3], fg: [u8; 3]) -> Vec<u8> {
        let mut px = Vec::with_capacity(w * h * 3);
        for y in 0..h {
            for x in 0..w {
                let on = (h * 40 / 100..h * 60 / 100).contains(&y)
                    && (w * 28 / 100..w * 72 / 100).contains(&x)
                    && (x * 24 / w) % 3 == 0;
                px.extend_from_slice(if on { &fg } else { &bg });
            }
        }
        px
    }

    #[test]
    fn the_name_is_matched_in_the_file_name_in_any_case_never_a_folder() {
        let n = name();
        assert_eq!(n.len(), 7);
        let up = n.to_ascii_uppercase();
        assert!(named(&format!("backgrounds/{n}.png")));
        assert!(named(&format!("backgrounds/2-{up}-wordmark.jpg")));
        assert!(named(&format!("backgrounds/dark/batou-{n}.webp")));
        assert!(!named(&format!("backgrounds/{n}/dusk.jpg")));
        assert!(!named("backgrounds/1-harbor.jpg"));
    }

    /// The same pixels hash as the survey's prototype hashed them
    /// (ADR 0420's survey, on this picture), so the shipped hashes
    /// compare with the ones made here.
    #[test]
    fn the_hash_is_the_surveys() {
        let h = Hash::of_rgb(320, 180, &mark(320, 180, [20, 20, 30], [200, 180, 250])).unwrap();
        assert_eq!(
            h.to_hex(),
            "861860861860861860861860861860861860861860861860618608618608618608618608618608618608618608618608"
        );
        assert_eq!(Hash::from_hex(&h.to_hex()), Some(h));
    }

    #[test]
    fn a_copy_resized_recoloured_or_inverted_is_caught() {
        let dark = Hash::of_rgb(320, 180, &mark(320, 180, [20, 20, 30], [200, 180, 250])).unwrap();
        let marks = Marks {
            sha256: BTreeSet::new(),
            hashes: vec![dark],
        };
        let light =
            Hash::of_rgb(1280, 720, &mark(1280, 720, [240, 236, 220], [40, 30, 60])).unwrap();
        assert!(light.distance(&dark) <= 8, "{}", light.distance(&dark));
        assert!(marks.matches("", Some(&light)));
        let green = Hash::of_rgb(640, 360, &mark(640, 360, [10, 40, 20], [120, 240, 160])).unwrap();
        assert!(marks.matches("", Some(&green)));
    }

    #[test]
    fn a_flat_picture_or_another_picture_is_not_a_mark() {
        let dark = Hash::of_rgb(320, 180, &mark(320, 180, [20, 20, 30], [200, 180, 250])).unwrap();
        let marks = Marks {
            sha256: BTreeSet::new(),
            hashes: vec![dark],
        };
        let flat = Hash::of_rgb(320, 180, &mark(320, 180, [20, 20, 30], [20, 20, 30])).unwrap();
        assert!(!marks.matches("", Some(&flat)));
        // A picture lighter towards its right: a gradient, not a mark.
        let mut grad = Vec::new();
        for _ in 0..180 {
            for x in 0..320u32 {
                let v = u8::try_from(x * 255 / 319).unwrap();
                grad.extend_from_slice(&[v, v, v]);
            }
        }
        let g = Hash::of_rgb(320, 180, &grad).unwrap();
        assert!(!marks.matches("", Some(&g)));
        // Too small to tell, or not its size: no hash.
        assert!(Hash::of_rgb(40, 20, &[0; 40 * 20 * 3]).is_none());
        assert!(Hash::of_rgb(320, 180, &[0; 10]).is_none());
    }

    #[test]
    fn a_byte_copy_is_caught_by_its_sum() {
        let marks = Marks::parse(&format!("# c\nsha256 {}\n", "ab".repeat(32))).unwrap();
        assert!(marks.matches(&"ab".repeat(32), None));
        assert!(!marks.matches(&"cd".repeat(32), None));
        assert!(Marks::parse("sha256 xyz\n").is_none());
        assert!(Marks::parse("dhash 00\n").is_none());
        assert!(Marks::parse("md5 00\n").is_none());
    }

    /// The shipped list reads whole; every mark has far more bits than
    /// the distance, so a flat picture is never one.
    #[test]
    fn the_shipped_marks_read_and_a_flat_picture_is_none_of_them() {
        let m = Marks::parse(MARKS).unwrap();
        assert_eq!(m.hashes.len(), 10);
        assert_eq!(m.sha256.len(), 206);
        assert_eq!(Marks::known(), &m);
        let none = Hash {
            up: [0; 3],
            down: [0; 3],
        };
        for h in &m.hashes {
            assert!(h.distance(&none) > 2 * MAX_DISTANCE, "{}", h.to_hex());
        }
        let flat = Hash::of_rgb(1920, 1080, &vec![30u8; 1920 * 1080 * 3]).unwrap();
        assert!(!m.matches("", Some(&flat)));
    }
}
