//! Zafaran night: the installer's palette, built on the Simurgh's saffron
//! gold (`#D9B66C`) and slate (`#22262E`), set into the Linux console's 16
//! slots for as long as the installer runs and drawn by slot, so the
//! console shows these values exactly (ADR 0069).

use ratatui::style::{Color, Style};
use std::io::Write as _;

/// Every console slot, by role. The Linux console paints a background only
/// from slots 0 to 7 (asked for 8 to 15 it paints that slot less eight), so
/// every colour drawn behind text (night, the card, the selected row, key
/// caps, buttons) is in the first eight; the rest are for text alone.
pub const PALETTE: [(u8, &str); 16] = [
    (0x0, "1A1D24"), // night: the screen
    (0x1, "E07A6A"), // clay: what cannot be undone, a stopped install
    (0x2, "2B303A"), // slate lift: key caps, buttons, the field being typed in
    (0x3, "E3A15A"), // amber: needs your attention
    (0x4, "D9B66C"), // saffron: the accent, the logo's gold
    (0x5, "3A3426"), // saffron veil: the selected row
    (0x6, "22262E"), // slate: the card, the logo's plate
    (0x7, "E9E4DA"), // ivory: text
    (0x8, "7FB8B0"), // firuze: the quiet second accent
    (0x9, "343A46"), // hairline: card edges, empty bar
    (0xA, "B4AFA5"), // parchment: secondary text
    (0xB, "7D8290"), // dusk: hints, key captions
    (0xC, "A8894A"), // ember: saffron's shadow
    (0xD, "F0D79C"), // gilt: saffron's light
    (0xE, "8FBF9A"), // sage: done
    (0xF, "F7F3EA"), // linen: headings
];

pub const NIGHT: Color = Color::Indexed(0);
pub const CLAY: Color = Color::Indexed(1);
pub const LIFT: Color = Color::Indexed(2);
pub const AMBER: Color = Color::Indexed(3);
pub const SAFFRON: Color = Color::Indexed(4);
pub const VEIL: Color = Color::Indexed(5);
pub const SLATE: Color = Color::Indexed(6);
pub const IVORY: Color = Color::Indexed(7);
pub const FIRUZE: Color = Color::Indexed(8);
pub const HAIRLINE: Color = Color::Indexed(9);
pub const PARCHMENT: Color = Color::Indexed(10);
pub const DUSK: Color = Color::Indexed(11);
pub const EMBER: Color = Color::Indexed(12);
pub const GILT: Color = Color::Indexed(13);
pub const SAGE: Color = Color::Indexed(14);
pub const LINEN: Color = Color::Indexed(15);

/// Text in slot `c`. Never with the bold attribute: the font is already
/// Terminus Bold, and the Linux console draws bold as the slot eight places
/// on (clay as hairline), not as a heavier stroke.
pub fn fg(c: Color) -> Style {
    Style::default().fg(c)
}

/// Sets the palette (`on`) or gives the console its own back. Only the
/// Linux console reads `ESC ] P`; anywhere else the installer draws with
/// that terminal's colours, and the reason is returned for the log.
///
/// # Errors
///
/// Says why the palette was not set.
pub fn set_palette(on: bool, term: Option<&str>) -> Result<(), String> {
    if term != Some("linux") {
        return Err(format!(
            "the palette is set only on the Linux console, and TERM is {}",
            term.unwrap_or("not set")
        ));
    }
    let mut out = std::io::stdout();
    let written = if on {
        PALETTE
            .iter()
            .try_for_each(|(i, hex)| write!(out, "\x1b]P{i:X}{hex}"))
    } else {
        write!(out, "\x1b]R")
    };
    written
        .and_then(|()| out.flush())
        .map_err(|e| format!("the palette could not be written to the console: {e}"))
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The accent and the card are the logo's own colours.
    #[test]
    fn the_palette_is_the_simurghs() {
        assert_eq!(PALETTE[4], (4, "D9B66C"));
        assert_eq!(PALETTE[6], (6, "22262E"));
        assert_eq!(SLATE, Color::Indexed(6));
        assert!(
            PALETTE
                .iter()
                .enumerate()
                .all(|(i, (s, _))| usize::from(*s) == i)
        );
    }

    #[test]
    fn a_terminal_other_than_the_console_says_why_it_keeps_its_colours() {
        let e = set_palette(true, Some("xterm-256color")).err();
        assert!(e.is_some_and(|e| e.contains("xterm-256color")));
        assert!(set_palette(true, None).is_err_and(|e| e.contains("not set")));
    }
}
