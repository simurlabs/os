//! ADR 0417: a fill drawn from a colour under words (a deleted line in
//! the editor's diff, a search match, a diagnostic's message, the shell's
//! danger and turquoise tiles) never makes words that read on the buffer
//! fail. Saman's Tokyo Night was told "`DiffDelete` is 4.0:1 in Neovim,
//! needs 4.5:1" although its red reads at 5.8:1 on its buffer: the fill
//! under it was 22 % of that red, whatever the red.

#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_theme::{
    BUILTIN, MIN_TEXT_CONTRAST, Rgb, Theme, builtin, drawn_contrast, nvim, render,
};

/// A theme of one's own with Tokyo Night's own palette: every colour
/// reads on its buffer; only the fills drawn from them did not.
const TOKYO: &str = r##"
name = "tokyo-night"
display_name = "Tokyo Night"
variant = "dark"

[colors]
base        = "#1E2030"
surface     = "#222436"
raised      = "#2F334D"
border      = "#3B4261"
text        = "#C8D3F5"
subtext     = "#A9B8E8"
muted       = "#A0A8D8"
accent      = "#82AAFF"
accent_soft = "#2D3F76"
turquoise   = "#86E1FC"
success     = "#C3E88D"
warning     = "#FFC777"
danger      = "#FF757F"

[terminal]
ansi = [
    "#1B1D2B", "#FF757F", "#C3E88D", "#FFC777", "#82AAFF", "#C099FF", "#86E1FC", "#828BB8",
    "#A0A8D8", "#FF8A92", "#C3E88D", "#FFC777", "#82AAFF", "#C099FF", "#86E1FC", "#C8D3F5",
]
"##;

#[test]
fn a_palette_that_reads_on_its_buffer_passes_in_the_editor() {
    let t = Theme::from_toml_str(TOKYO).expect("parses");
    let c = &t.colors;
    for (what, col) in [
        ("danger", c.danger),
        ("warning", c.warning),
        ("text", c.text),
    ] {
        assert!(
            col.contrast(c.surface) >= MIN_TEXT_CONTRAST,
            "{what} reads on the buffer: the case is about the fills"
        );
    }
    let issues = t.check();
    assert!(issues.is_empty(), "{issues:#?}");
}

/// Every colour a fill is drawn from, on every built-in, moved through
/// lightness while it still reads on the buffer: the words on its fill
/// read too.
#[test]
fn a_fill_never_makes_words_that_read_on_the_buffer_fail() {
    for (name, _) in BUILTIN {
        let base = builtin(name).expect("exists").expect("parses");
        for step in 0..=40u8 {
            for dark_first in [false, true] {
                let mut t = base.clone();
                let v = if dark_first { 255 - step * 6 } else { step * 6 };
                let probe = |r: u8, g: u8, b: u8| -> Rgb {
                    // A hue of each kind at this lightness.
                    Rgb(r.max(v / 2), g.max(v / 3), b.max(v / 4))
                };
                t.colors.danger = probe(v, 0x40, 0x50);
                t.colors.warning = probe(v, v, 0x30);
                t.terminal.ansi[4] = probe(0x40, 0x70, v);
                let p = nvim::palette(&t);
                for (what, words, fill) in [
                    ("DiffDelete", p.error, p.diff_delete),
                    ("DiffAdd", p.fg, p.diff_add),
                    ("DiffChange", p.fg, p.diff_change),
                    ("DiffText", p.fg, p.diff_text),
                    ("Search", p.fg, p.search),
                    (
                        "shell danger tile",
                        t.colors.danger,
                        render::soft(&t, t.colors.danger),
                    ),
                    (
                        "text on the danger tile",
                        t.colors.text,
                        render::soft(&t, t.colors.danger),
                    ),
                ] {
                    if drawn_contrast(&t, words, p.bg) < MIN_TEXT_CONTRAST {
                        continue;
                    }
                    let r = drawn_contrast(&t, words, fill);
                    assert!(
                        r >= MIN_TEXT_CONTRAST,
                        "{name} {what}: {words} on {fill} is {r:.2}:1 though {words} reads on the buffer {}",
                        p.bg
                    );
                }
            }
        }
    }
}

/// The fills of a theme that reads are what they were: 22 % (dark) or
/// 14 % (light) of the colour over the buffer, so no built-in changes.
#[test]
fn a_fill_that_reads_is_drawn_as_before() {
    let night = builtin("night").expect("exists").expect("parses");
    let p = nvim::palette(&night);
    let want = |c: Rgb, a: f64| {
        let s = night.colors.surface;
        let ch = |x: u8, y: u8| {
            let v = f64::from(x) * a + f64::from(y) * (1.0 - a);
            #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
            let v = v.round().clamp(0.0, 255.0) as u8;
            v
        };
        Rgb(ch(c.0, s.0), ch(c.1, s.1), ch(c.2, s.2))
    };
    assert_eq!(p.diff_delete, want(night.colors.danger, 0.22));
    assert_eq!(p.diff_add, want(night.colors.success, 0.22));
}
