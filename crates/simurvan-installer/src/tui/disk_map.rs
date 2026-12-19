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

/// The disk's name: its model, else what kind of disk it is by how it is
/// attached (`Virtio disk`, `NVMe drive`, `USB drive`), else `Disk`.
pub fn name(d: &Disk) -> String {
    d.model
        .as_deref()
        .map(str::trim)
        .filter(|m| !m.is_empty())
        .map_or_else(|| attached(d).to_owned(), str::to_owned)
}

/// A disk without a model, named by its transport (lsblk's `TRAN`) or,
/// where lsblk reports none, by its kernel name (`vda`, `nvme0n1`,
/// `mmcblk0`).
fn attached(d: &Disk) -> &'static str {
    let tag = tag(d);
    match d.transport.as_deref().map_or("", str::trim) {
        "virtio" => "Virtio disk",
        "nvme" => "NVMe drive",
        "usb" => "USB drive",
        "sata" | "ata" => "SATA disk",
        "mmc" => "Memory card",
        "sas" | "scsi" | "spi" | "fc" | "iscsi" => "SCSI disk",
        _ if tag.starts_with("vd") => "Virtio disk",
        _ if tag.starts_with("nvme") => "NVMe drive",
        _ if tag.starts_with("mmcblk") => "Memory card",
        _ if d.removable => "Removable disk",
        _ => "Disk",
    }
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

fn stretch(p: &Part) -> Stretch {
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
}

/// The disk's free space, `bytes` in all, as one stretch: shown from
/// 1 GiB, as the disk's box says it.
fn free(bytes: u64) -> Option<Stretch> {
    (bytes >= 1 << 30).then(|| Stretch {
        colour: HAIRLINE,
        bytes,
        word: "free".into(),
    })
}

fn now(d: &Disk) -> Vec<Stretch> {
    let mut out: Vec<Stretch> = d.parts.iter().map(stretch).collect();
    let used: u64 = d.parts.iter().map(|p| p.size).sum();
    out.extend(free(d.size.saturating_sub(used)));
    out
}

/// The disk as `plan` leaves it. On free space: every partition it keeps,
/// the chosen gap as Simurvan (the unfinished Simurvan partitions inside
/// it, which the plan removes, are part of it: [`Plan::reclaims`]), and
/// the free space outside that gap, untouched, still free; together the
/// whole disk, as before.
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
            let kept: Vec<&Part> = plan
                .disk
                .parts
                .iter()
                .filter(|p| !plan.reclaims(p))
                .collect();
            let used: u64 = kept.iter().map(|p| p.size).sum();
            let mut v: Vec<Stretch> = kept.into_iter().map(stretch).collect();
            v.push(simurvan(gap.bytes()));
            v.extend(free(
                plan.disk
                    .size
                    .saturating_sub(used)
                    .saturating_sub(gap.bytes()),
            ));
            v
        }
    }
}

/// The map: each stretch as wide as its share of `width` (at least one
/// cell), a gap of one cell between stretches, drawn in lower half blocks
/// so it reads as a bar resting on its legend.
fn bar(parts: &[Stretch], width: usize) -> Vec<Span<'static>> {
    if parts.is_empty() {
        return vec![Span::styled(BAR.repeat(width), fg(HAIRLINE))];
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
        out.push(Span::styled(BAR.repeat(n), fg(s.colour)));
    }
    out
}

/// The cell the map is drawn in, and its legend's swatch.
const BAR: &str = "\u{2584}";
/// Between two entries of the legend.
const LEGEND_GAP: usize = 4;

/// One entry of the legend: a swatch in the stretch's colour, what it is,
/// its size. `▄▄ Linux “home” 200 GB`.
fn entry(s: &Stretch) -> Vec<Span<'static>> {
    // Words in a colour too dim to read on the card are said in
    // parchment; the swatch keeps the stretch's own colour.
    let c = if [HAIRLINE, LIFT, DUSK].contains(&s.colour) {
        PARCHMENT
    } else {
        s.colour
    };
    vec![
        Span::styled(BAR.repeat(2), fg(s.colour)),
        Span::styled(format!(" {}", s.word), fg(c)),
        Span::styled(format!(" {}", size(s.bytes)), fg(IVORY)),
    ]
}

/// The legend under a map, `width` columns at most: its entries in the
/// map's order, a new line only between two entries, never inside one.
fn legend(parts: &[Stretch], width: usize) -> Vec<Vec<Span<'static>>> {
    if parts.is_empty() {
        return vec![vec![Span::styled("empty", fg(PARCHMENT))]];
    }
    let mut lines: Vec<Vec<Span<'static>>> = vec![Vec::new()];
    let mut used = 0;
    for s in parts {
        let e = entry(s);
        let w: usize = e.iter().map(Span::width).sum();
        if used > 0 && used + LEGEND_GAP + w > width {
            lines.push(Vec::new());
            used = 0;
        }
        if let Some(line) = lines.last_mut() {
            if used > 0 {
                line.push(Span::raw(" ".repeat(LEGEND_GAP)));
                used += LEGEND_GAP;
            }
            used += w;
            line.extend(e);
        }
    }
    lines
}

/// What is on `d` now: the map and its legend, `indent` columns in.
pub fn map_now(d: &Disk, width: usize, indent: usize) -> Vec<Line<'static>> {
    let p = now(d);
    let lead = || Span::raw(" ".repeat(indent));
    let mut b = vec![lead()];
    b.extend(bar(&p, width));
    let mut out = vec![Line::from(b)];
    for l in legend(&p, width) {
        let mut w = vec![lead()];
        w.extend(l);
        out.push(Line::from(w));
    }
    out
}

/// The disk before and after `plan`: `Now` and `After` in a column
/// `label_w` wide, `indent` columns in, each map with its legend under it.
pub fn before_after(
    plan: &Plan,
    width: usize,
    indent: usize,
    label_w: usize,
) -> Vec<Line<'static>> {
    let (b, a) = (now(&plan.disk), after(plan));
    let mut out = Vec::new();
    for (t, s) in [("Now", &b), ("After", &a)] {
        let mut row = vec![Span::styled(
            format!("{}{t:<label_w$}", " ".repeat(indent)),
            fg(PARCHMENT),
        )];
        row.extend(bar(s, width));
        out.push(Line::from(row));
        for l in legend(s, width) {
            let mut w = vec![Span::raw(" ".repeat(indent + label_w))];
            w.extend(l);
            out.push(Line::from(w));
        }
    }
    out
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

    /// ADR 0182: every entry of the legend has a swatch in its stretch's
    /// colour on the bar, free space included, in the bar's order, and the
    /// legend breaks between entries only.
    #[test]
    fn the_legend_pairs_each_stretch_with_its_colour() {
        let s = |bytes, colour, word: &str| Stretch {
            colour,
            bytes,
            word: word.into(),
        };
        let parts = [
            s(1 << 30, DUSK, "start-up"),
            s(100 << 30, FIRUZE, "NTFS"),
            s(50 << 30, HAIRLINE, "free"),
        ];
        let lines = legend(&parts, 80);
        assert_eq!(lines.len(), 1);
        let swatches: Vec<_> = lines[0]
            .iter()
            .filter(|p| p.content == BAR.repeat(2))
            .map(|p| p.style.fg)
            .collect();
        assert_eq!(swatches, [Some(DUSK), Some(FIRUZE), Some(HAIRLINE)]);
        let narrow = legend(&parts, 24);
        assert_eq!(narrow.len(), 3, "one entry a line, never cut");
        for l in &narrow {
            assert_eq!(l.iter().filter(|p| p.content == BAR.repeat(2)).count(), 1);
        }
    }

    /// Review of the install path: the free-space "After" map is what the
    /// plan writes. A disk with two free stretches and an unfinished
    /// Simurvan partition inside the chosen one: the partition goes (the
    /// plan reclaims it), the chosen gap becomes Simurvan, the other free
    /// stretch stays free, and the whole map is the whole disk.
    #[test]
    fn after_a_free_space_install_shows_the_disk_the_plan_writes() {
        use simurvan_install_core::answers::Answers;
        use simurvan_install_core::disks::Gap;
        const GIB: u64 = 1 << 30;
        let at = |n: u32, size: u64, fstype: &str, label: Option<&str>| Part {
            path: format!("/dev/vda{n}"),
            ..part(size, fstype, label)
        };
        let disk = Disk {
            path: "/dev/vda".into(),
            size: 100 * GIB,
            model: None,
            serial: None,
            wwn: None,
            id_link: None,
            transport: None,
            removable: false,
            read_only: false,
            parts: vec![
                at(1, GIB, "vfat", Some("EFI system partition")),
                at(2, 40 * GIB, "ntfs", None),
                at(3, 9 * GIB, "btrfs", Some("Simurvan (unfinished)")),
            ],
            refused: None,
            table: None,
            held: Vec::new(),
        };
        // The unfinished root (9 GiB) and the 10 GiB after it; 40 GiB free
        // elsewhere on the disk is not the plan's.
        let gap = Gap {
            start: 0,
            end: (19 * GIB / 512) - 1,
            sector: 512,
        };
        let plan = Plan {
            disk,
            answers: Answers::default(),
            target: Target::Free {
                gap,
                reclaim: vec![3],
                esp: 4,
                root: 3,
            },
        };
        let a = after(&plan);
        let words: Vec<(&str, u64)> = a.iter().map(|s| (s.word.as_str(), s.bytes)).collect();
        assert_eq!(
            words,
            [
                ("start-up", GIB),
                ("NTFS", 40 * GIB),
                ("Simurvan", 19 * GIB),
                ("free", 40 * GIB),
            ]
        );
        assert_eq!(a.iter().map(|s| s.bytes).sum::<u64>(), plan.disk.size);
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
