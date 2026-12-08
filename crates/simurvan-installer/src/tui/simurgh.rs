//! Saman's Simurgh (docs/assets/simurgh) in console cells: half blocks, so
//! each half cell is a square pixel (`packaging/simurgh/cells.py` makes the
//! art from the logo's SVG). Light passes through it like light over gold
//! leaf; the light is drawn from the frame count, so it never waits for
//! anything and never holds a key back.

use super::theme::{EMBER, GILT, SAFFRON, fg};
use ratatui::text::{Line, Span};

/// The bird at four widths, largest first.
const ART: [&str; 4] = [
    include_str!("simurgh-60.txt"),
    include_str!("simurgh-48.txt"),
    include_str!("simurgh-34.txt"),
    include_str!("simurgh-24.txt"),
];

/// Frames for one pass of the light, at the animation's 60 ms a frame.
const SWEEP: usize = 84;

pub struct Simurgh {
    rows: Vec<&'static str>,
    width: usize,
}

impl Simurgh {
    /// The largest bird that fits `cols` x `rows` cells.
    pub fn fitting(cols: u16, rows: u16) -> Option<Self> {
        ART.iter()
            .map(|a| {
                let rows: Vec<&str> = a.lines().collect();
                let width = rows.iter().map(|r| r.chars().count()).max().unwrap_or(0);
                Self { rows, width }
            })
            .find(|s| s.width <= usize::from(cols) && s.rows.len() <= usize::from(rows))
    }

    pub fn height(&self) -> u16 {
        u16::try_from(self.rows.len()).unwrap_or(u16::MAX)
    }

    pub fn width(&self) -> u16 {
        u16::try_from(self.width).unwrap_or(u16::MAX)
    }

    /// The bird centred in `room` columns at frame `tick`, its first
    /// `shown` columns drawn (all of them once it has drawn itself in).
    pub fn lines(&self, room: u16, tick: usize, shown: usize) -> Vec<Line<'static>> {
        let pad = usize::from(room).saturating_sub(self.width) / 2;
        // The light's diagonal (a cell is two pixels tall), entering from
        // the left before the bird and leaving after it.
        let span = self.width + 2 * self.rows.len() + 16;
        let light = (tick % SWEEP) * span / SWEEP;
        self.rows
            .iter()
            .enumerate()
            .map(|(y, row)| {
                let mut spans = vec![Span::raw(" ".repeat(pad))];
                spans.extend(row.chars().enumerate().map(|(x, c)| {
                    if x >= shown || c == ' ' {
                        return Span::raw(" ");
                    }
                    let d = (x + 2 * y + 8).abs_diff(light);
                    let col = match d {
                        0..=2 => GILT,
                        3..=5 => SAFFRON,
                        // A soft shadow trails the light.
                        _ if x + 2 * y + 8 < light && d <= 9 => EMBER,
                        _ => SAFFRON,
                    };
                    Span::styled(c.to_string(), fg(col))
                }));
                Line::from(spans)
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its fixture cannot be made"
    )]
    use super::*;

    #[test]
    fn the_largest_bird_that_fits_is_drawn_and_none_when_nothing_fits() {
        let big = Simurgh::fitting(160, 50).map(|s| s.width());
        let small = Simurgh::fitting(40, 14).map(|s| s.width());
        assert!(big > small && small.is_some(), "{big:?} {small:?}");
        assert!(Simurgh::fitting(10, 4).is_none());
    }

    #[test]
    fn the_light_moves_and_every_frame_is_the_bird() {
        let s = Simurgh::fitting(80, 30).expect("a bird fits 80x30");
        let text = |t| -> String {
            s.lines(80, t, usize::MAX)
                .iter()
                .flat_map(|l| l.spans.iter().map(|p| p.content.to_string()))
                .collect()
        };
        let colours = |t| -> Vec<_> {
            s.lines(80, t, usize::MAX)
                .iter()
                .flat_map(|l| l.spans.iter().map(|p| p.style.fg))
                .collect()
        };
        assert_eq!(text(0), text(40), "the shape never changes");
        assert_ne!(colours(10), colours(40), "the light moves");
        let none: String = s.lines(80, 0, 0).iter().map(ToString::to_string).collect();
        assert!(none.trim().is_empty(), "not drawn in yet");
    }
}
