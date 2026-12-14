//! A disk as a person sees it: its name and size, a map of what is on it
//! drawn to scale, the same in words, and how it looks after the install.

use super::theme::{AMBER, DUSK, FIRUZE, HAIRLINE, IVORY, LIFT, PARCHMENT, SAFFRON, fg};
use ratatui::style::Color;
use ratatui::text::{Line, Span};
use simurvan_install_core::disks::{Disk, Part};
use simurvan_install_core::plan::{ESP_SIZE, Plan, Target};

/// A size as the disk's box says it, in binary units: `20 GB`, `931 GB`,
/// `1.8 TB`, `512 MB`.
pub fn size(bytes: u64) -> String {
    const GIB: u64 = 1 << 30;
    const TIB: u64 = 1 << 40;
    #[allow(clippy::cast_precision_loss, reason = "a size shown to one decimal")]
    let f = |v: u64, unit: u64| v as f64 / unit as f64;
    match bytes {
        b if b >= TIB => format!("{:.1} TB", f(b, TIB)).replace(".0 ", " "),
        b if b >= 10 * GIB => format!("{:.0} GB", f(b, GIB)),
        b if b >= GIB => format!("{:.1} GB", f(b, GIB)).replace(".0 ", " "),
        b => format!("{} MB", b >> 20),
    }
}

/// The disk's name: its model, else what it is.
pub fn name(d: &Disk) -> String {
    d.model
        .as_deref()
        .map(str::trim)
        .filter(|m| !m.is_empty())
        .map_or_else(|| "Disk".to_owned(), str::to_owned)
}

/// `Samsung 980 PRO · 1 TB`.
pub fn title(d: &Disk) -> String {
    format!("{} \u{00B7} {}", name(d), size(d.size))
}

/// What tells `d` apart from another disk in `all` with the same
/// [`title`] (audit RC-3): its device tag and serial, else its
/// `/dev/disk/by-id` name, else the tag alone. `None` when no other disk
/// shares its title, so the title alone names it.
pub fn which(d: &Disk, all: &[Disk]) -> Option<String> {
    let t = title(d);
    if !all.iter().any(|o| o.path != d.path && title(o) == t) {
        return None;
    }
    let tag = tag(d);
    let some = |v: Option<&str>| {
        v.map(str::trim)
            .filter(|v| !v.is_empty())
            .map(str::to_owned)
    };
    Some(
        match (some(d.serial.as_deref()), some(d.id_link.as_deref())) {
            (Some(serial), _) => format!("{tag}, serial {serial}"),
            (None, Some(id)) => format!("{tag}, {id}"),
            (None, None) => tag.to_owned(),
        },
    )
}

/// The device's short name (`sda`), shown dim, never asked for.
pub fn tag(d: &Disk) -> &str {
    d.path.rsplit('/').next().unwrap_or(&d.path)
}

/// What a partition holds, in words, and its colour on the map.
pub fn kind(p: &Part) -> (&'static str, Color) {
    let label = p.label.as_deref().unwrap_or("");
    if label.starts_with("Simurvan") {
        return ("Simurvan", SAFFRON);
    }
    match p.fstype.as_deref().unwrap_or("") {
        "ntfs" | "ntfs3" => ("NTFS", FIRUZE),
        "BitLocker" => ("BitLocker", FIRUZE),
        "vfat" | "fat32" | "fat16" | "fat12" if p.size < 2 << 30 => ("start-up", DUSK),
        "vfat" | "fat32" | "fat16" | "fat12" | "exfat" => ("files (FAT)", PARCHMENT),
        "ext4" | "ext3" | "ext2" | "btrfs" | "xfs" | "f2fs" | "jfs" => ("Linux", PARCHMENT),
        "crypto_LUKS" => ("encrypted", AMBER),
        "swap" => ("swap", DUSK),
        "apfs" => ("APFS", PARCHMENT),
        "hfsplus" => ("HFS+", PARCHMENT),
        "iso9660" => ("installer", DUSK),
        _ => ("unformatted", LIFT),
    }
}

/// A stretch of the map: its colour, its size, and what it is.
struct Stretch {
    colour: Color,
    bytes: u64,
    word: String,
}

fn now(d: &Disk) -> Vec<Stretch> {
    let mut out: Vec<Stretch> = d
        .parts
        .iter()
        .map(|p| {
            let (w, c) = kind(p);
            Stretch {
                colour: c,
                bytes: p.size,
                word: match &p.label {
                    Some(l) if w == "Linux" || w == "files (FAT)" => {
                        format!("{w} \u{201c}{l}\u{201d}")
                    }
                    _ => w.to_owned(),
                },
            }
        })
        .collect();
    let used: u64 = d.parts.iter().map(|p| p.size).sum();
    if d.size.saturating_sub(used) >= 1 << 30 {
        out.push(Stretch {
            colour: HAIRLINE,
            bytes: d.size - used,
            word: "free".into(),
        });
    }
    out
}

fn after(plan: &Plan) -> Vec<Stretch> {
    let simurvan = |bytes| Stretch {
        colour: SAFFRON,
        bytes,
        word: "Simurvan".into(),
    };
    match &plan.target {
        Target::Disk => vec![
            Stretch {
                colour: DUSK,
                bytes: ESP_SIZE,
                word: "start-up".into(),
            },
            simurvan(plan.disk.size.saturating_sub(ESP_SIZE)),
        ],
        Target::Free { gap, .. } => {
            let mut v: Vec<Stretch> = now(&plan.disk)
                .into_iter()
                .filter(|s| s.word != "free")
                .collect();
            v.push(simurvan(gap.bytes()));
            v
        }
    }
}

/// The map: each stretch as wide as its share of `width` (at least one
/// cell), a gap of one cell between stretches.
fn bar(parts: &[Stretch], width: usize) -> Vec<Span<'static>> {
    if parts.is_empty() {
        return vec![Span::styled("\u{2591}".repeat(width), fg(HAIRLINE))];
    }
    let room = width.saturating_sub(parts.len() - 1).max(parts.len());
    let total: u64 = parts.iter().map(|s| s.bytes).sum::<u64>().max(1);
    let mut cells: Vec<usize> = parts
        .iter()
        .map(|s| {
            usize::try_from(u128::from(s.bytes) * room as u128 / u128::from(total))
                .unwrap_or(0)
                .max(1)
        })
        .collect();
    // Rounding is given to (or taken from) the largest stretch.
    let sum: usize = cells.iter().sum();
    if let Some(big) = (0..cells.len()).max_by_key(|&i| parts[i].bytes) {
        cells[big] = (cells[big] + room).saturating_sub(sum).max(1);
    }
    let mut out = Vec::new();
    for (i, (s, n)) in parts.iter().zip(cells).enumerate() {
        if i > 0 {
            out.push(Span::raw(" "));
        }
        let glyph = if s.colour == HAIRLINE {
            "\u{2591}"
        } else {
            "\u{2588}"
        };
        out.push(Span::styled(glyph.repeat(n), fg(s.colour)));
    }
    out
}

/// The map in words: `NTFS 512 GB · Linux “home” 200 GB · free 288 GB`.
fn words(parts: &[Stretch]) -> Vec<Span<'static>> {
    if parts.is_empty() {
        return vec![Span::styled("empty", fg(PARCHMENT))];
    }
    let mut out = Vec::new();
    for (i, s) in parts.iter().enumerate() {
        if i > 0 {
            out.push(Span::styled("  \u{00B7}  ", fg(DUSK)));
        }
        let c = if s.colour == HAIRLINE || s.colour == LIFT {
            PARCHMENT
        } else {
            s.colour
        };
        out.push(Span::styled(s.word.clone(), fg(c)));
        out.push(Span::styled(format!(" {}", size(s.bytes)), fg(IVORY)));
    }
    out
}

/// What is on `d` now: the map and its words, `indent` columns in.
pub fn map_now(d: &Disk, width: usize, indent: usize) -> [Line<'static>; 2] {
    let p = now(d);
    with_indent(indent, bar(&p, width), words(&p))
}

/// The disk before and after `plan`, each with its label.
pub fn before_after(plan: &Plan, width: usize) -> Vec<Line<'static>> {
    let (b, a) = (now(&plan.disk), after(plan));
    let label = |t: &str| Span::styled(format!("  {t:<7}"), fg(DUSK));
    let row = |t: &str, s: &[Stretch]| {
        let mut l = vec![label(t)];
        l.extend(bar(s, width));
        Line::from(l)
    };
    let said = |s: &[Stretch]| {
        let mut w = vec![Span::raw(" ".repeat(9))];
        w.extend(words(s));
        Line::from(w)
    };
    vec![row("Now", &b), said(&b), row("After", &a), said(&a)]
}

fn with_indent(n: usize, bar: Vec<Span<'static>>, words: Vec<Span<'static>>) -> [Line<'static>; 2] {
    let lead = || Span::raw(" ".repeat(n));
    let mut b = vec![lead()];
    b.extend(bar);
    let mut w = vec![lead()];
    w.extend(words);
    [Line::from(b), Line::from(w)]
}

#[cfg(test)]
mod tests {
    use super::*;

    fn part(size: u64, fstype: &str, label: Option<&str>) -> Part {
        Part {
            path: "/dev/x1".into(),
            size,
            fstype: Some(fstype.into()),
            label: label.map(str::to_owned),
            mountpoints: Vec::new(),
        }
    }

    #[test]
    fn sizes_read_like_the_disks_box() {
        assert_eq!(size(20 << 30), "20 GB");
        assert_eq!(size(1_000_204_886_016), "932 GB");
        assert_eq!(size(2 << 40), "2 TB");
        assert_eq!(size(1_536 << 20), "1.5 GB");
        assert_eq!(size(512 << 20), "512 MB");
    }

    #[test]
    fn partitions_are_said_in_words() {
        assert_eq!(kind(&part(500 << 30, "ntfs", None)).0, "NTFS");
        assert_eq!(kind(&part(100 << 20, "vfat", Some("EFI"))).0, "start-up");
        assert_eq!(kind(&part(50 << 30, "ext4", None)).0, "Linux");
        assert_eq!(
            kind(&part(50 << 30, "btrfs", Some("Simurvan"))).0,
            "Simurvan"
        );
    }

    #[test]
    fn the_map_is_to_scale_and_fills_its_width() {
        let s = |bytes, colour| Stretch {
            colour,
            bytes,
            word: String::new(),
        };
        let spans = bar(&[s(1, DUSK), s(3, FIRUZE), s(4, HAIRLINE)], 40);
        let width: usize = spans.iter().map(Span::width).sum();
        assert_eq!(width, 40);
        let cells = |c| {
            spans
                .iter()
                .filter(|p| p.style.fg == Some(c))
                .map(Span::width)
                .sum::<usize>()
        };
        assert!(cells(DUSK) >= 1 && cells(FIRUZE) < cells(HAIRLINE));
    }
}
