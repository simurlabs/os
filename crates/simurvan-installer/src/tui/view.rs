//! What each screen draws (ADR 0069, ADR 0084, ADR 0177). *Welcome* is a
//! title screen: the Simurgh whole and at rest, one wave of light over it
//! as the installer starts, *Welcome to Simurvan* and *Press Enter to
//! continue* under it, and a quiet line for each check that failed (its
//! details behind D); no card, no thread, no key caps. From *Keyboard* on,
//! the journey: at the top of every screen the Simurgh gathers from its
//! thirty birds as the journey goes on; under it a thin gold thread runs
//! through the steps; then one rounded slate card with what the screen
//! asks, the key caps at the bottom (Disk, How and Summary: ADR 0182).
//! Words only: what the install does in detail is in its log.

use super::canvas::{self, Canvas, LIGHT};
use super::disk_map;
use super::simurgh::{self, Gather, Simurgh};
use super::theme::{
    AMBER, CLAY, DUSK, EMBER, FIRUZE, GILT, HAIRLINE, IVORY, LIFT, LINEN, NIGHT, PARCHMENT,
    SAFFRON, SAGE, SLATE, VEIL, fg,
};
use super::{
    App, FADE_FRAMES, HowStep, INSTALL_LOG, Picker, RAction, RESCUE_MENU, RStage, Screen, WAction,
    YOU, fit, fmt_left, fmt_secs, printable, qr_rows,
};
use ratatui::layout::Rect;
use ratatui::style::{Color, Style};
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, BorderType, Borders, Clear, Padding, Paragraph, Wrap};
use simurvan_install_core::answers::Install;
use simurvan_install_core::disks::{Disk, MIN_SIZE};
use simurvan_install_core::hardware::Level;
use simurvan_install_core::medium::{Signer, Verdict};
use simurvan_install_core::plan::Plan;
use simurvan_install_core::regions::Zone;
use simurvan_install_core::rescue;

/// The steps of the guided install, as the thread names them.
pub const STEPPER: [&str; 8] = [
    "Welcome",
    "Keyboard",
    "Disk",
    "How",
    "You",
    "Time zone",
    "Summary",
    "Installing",
];

/// Where the thread is: the index of the current screen in [`STEPPER`].
pub fn stepper_at(screen: Screen) -> usize {
    match screen {
        Screen::Welcome | Screen::Rescue | Screen::Wifi => 0,
        Screen::Keyboard => 1,
        Screen::Disk => 2,
        Screen::How => 3,
        Screen::You => 4,
        Screen::Region => 5,
        Screen::Summary => 6,
        Screen::Installing | Screen::Done => 7,
    }
}

/// The install's twelve steps as six stages a person can follow: a name
/// each, and the last step of each.
pub const STAGES: [(&str, usize); 6] = [
    ("Getting ready", 1),
    ("Preparing the disk", 4),
    ("Copying the system", 6),
    ("Making it yours", 9),
    ("Setting up start-up", 10),
    ("Checking everything", 11),
];

/// The card's width.
const CARD_W: u16 = 96;
/// *Done*'s card with a recovery key: wide enough for the key's QR code
/// beside its words, under the bird where it rests.
const DONE_W: u16 = 112;

/// The card's width on this screen.
fn card_w(app: &App) -> u16 {
    if app.screen == Screen::Done && app.outcome == Some(Ok(())) && app.recovery.is_some() {
        DONE_W
    } else {
        CARD_W
    }
}
/// Frames the thread takes to reach the next step.
const GROW: usize = 10;
/// Frames the light takes to run along the thread when the install is done.
pub const SHINE: usize = 20;
/// Frames the install's card takes to open out into *Done*'s.
const CARD_GROW: usize = 12;
/// Columns a typed field's label takes, and the field's own width.
const LABEL_W: usize = 15;
const FIELD_W: usize = 40;

/// Of the thirty birds, how many are home on a screen of the journey
/// before the install: a few more with each step (ADR 0084).
pub fn gathered_on(screen: Screen) -> usize {
    match screen {
        Screen::Welcome | Screen::Rescue | Screen::Wifi => 2,
        Screen::Keyboard => 5,
        Screen::Disk => 8,
        Screen::How => 11,
        Screen::You => 14,
        Screen::Region => 17,
        Screen::Summary | Screen::Installing => 20,
        Screen::Done => simurgh::BIRDS,
    }
}

/// How many are home now, and how far the next one is (of 1000) while the
/// install runs: the last ten come home with the install itself.
pub fn gathered(app: &App) -> (usize, Option<u16>) {
    let running = |app: &App| {
        let p = usize::from(app.estimate().permille.min(1000));
        let home = 20 + p * 10 / 1000;
        let next = u16::try_from(p * 10 % 1000).unwrap_or(0);
        (home.min(simurgh::BIRDS), Some(next))
    };
    match app.screen {
        Screen::Installing => running(app),
        Screen::Done if app.outcome == Some(Ok(())) => (simurgh::BIRDS, None),
        Screen::Done => (running(app).0, None),
        s => (gathered_on(s), None),
    }
}

fn hint(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), fg(DUSK))
}

fn text(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), fg(IVORY))
}

fn heading(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), fg(LINEN))
}

fn blank() -> Line<'static> {
    Line::raw("")
}

/// One row of a list: the selected one on the saffron veil, with a marker.
fn choice(text: &str, sel: bool, enabled: bool) -> Line<'static> {
    let st = match (sel, enabled) {
        (true, _) => Style::default().fg(LINEN).bg(VEIL),
        (false, true) => fg(IVORY),
        (false, false) => fg(DUSK),
    };
    let mark = if sel { " \u{203a} " } else { "   " };
    Line::from(vec![
        Span::styled(mark, if sel { fg(SAFFRON).bg(VEIL) } else { st }),
        Span::styled(format!("{text} "), st),
    ])
}

/// A typed field, two rows: its label at the right of a column, what is
/// typed (dots for a secret) with a caret, and a line under it, gold while
/// it is the one being typed in.
fn field(app: &App, label: &str, value: &str, secret: bool, sel: bool) -> Vec<Line<'static>> {
    field_with(app, label, value, secret, sel, String::new())
}

fn field_with(
    app: &App,
    label: &str,
    value: &str,
    secret: bool,
    sel: bool,
    after: String,
) -> Vec<Line<'static>> {
    let shown: String = if secret {
        "\u{2022}".repeat(value.chars().count())
    } else {
        value.to_owned()
    };
    // The end of a long value stays in view, where the caret is.
    let n = shown.chars().count();
    let shown: String = shown.chars().skip(n.saturating_sub(FIELD_W - 2)).collect();
    let caret = if sel && (app.tick / 8).is_multiple_of(2) {
        "\u{258C}"
    } else {
        " "
    };
    let label_w = LABEL_W.max(label.chars().count());
    let pad = FIELD_W.saturating_sub(shown.chars().count() + 1);
    vec![
        Line::from(vec![
            Span::styled(
                format!("{label:>label_w$}   "),
                fg(if sel { SAFFRON } else { DUSK }),
            ),
            Span::styled(shown, fg(if sel { LINEN } else { IVORY })),
            Span::styled(caret, fg(SAFFRON)),
            Span::raw(" ".repeat(pad)),
        ]),
        Line::from(vec![
            Span::raw(" ".repeat(label_w + 3)),
            Span::styled(
                (if sel { "\u{2501}" } else { "\u{2500}" }).repeat(FIELD_W),
                fg(if sel { SAFFRON } else { HAIRLINE }),
            ),
            Span::styled(after, fg(DUSK)),
        ]),
    ]
}

/// A searchable list: the search field, then a window of rows around the
/// selection.
fn picker_lines(
    app: &App,
    p: &Picker,
    rows: &dyn Fn(usize) -> String,
    height: usize,
) -> Vec<Line<'static>> {
    let count = if p.shown.is_empty() {
        String::new()
    } else {
        format!("   {} of {}", p.sel + 1, p.shown.len())
    };
    let mut lines = field_with(app, "Search", &p.query, false, true, count);
    lines.push(blank());
    if p.shown.is_empty() {
        lines.push(hint("   nothing matches; Backspace to widen the search"));
        return lines;
    }
    let h = height.max(3);
    let start = p
        .sel
        .saturating_sub(h / 2)
        .min(p.shown.len().saturating_sub(h));
    for (pos, i) in p.shown.iter().enumerate().skip(start).take(h) {
        lines.push(choice(&rows(*i), pos == p.sel, true));
    }
    lines
}

/// Where each step's mark sits on a thread `width` columns wide: in from
/// each end by half the name under it, so every name fits under its mark.
fn stops(width: usize) -> Vec<usize> {
    let n = STEPPER.len();
    let first = STEPPER[0].chars().count() / 2;
    let last = STEPPER[n - 1].chars().count() / 2;
    let span = width.saturating_sub(first + last + 1);
    (0..n).map(|i| first + i * span / (n - 1)).collect()
}

fn ease(t: f32) -> f32 {
    1.0 - (1.0 - t.clamp(0.0, 1.0)).powi(3)
}

/// The journey as one thin thread: gold up to where the install is (it
/// draws itself on to the new step as the screen comes), a mark at every
/// step, and their names under it where they fit (else the current one).
pub fn thread(app: &App, width: u16) -> Vec<Line<'static>> {
    let w = usize::from(width).max(STEPPER.len());
    let at = stepper_at(app.screen);
    let finished = app.screen == Screen::Done && app.outcome == Some(Ok(()));
    let failed = app.screen == Screen::Done && matches!(app.outcome, Some(Err(_)));
    let x = stops(w);
    let came = stepper_at(app.came_from);
    let lit_to = if finished {
        w
    } else if came < at && app.since < GROW {
        #[allow(
            clippy::cast_precision_loss,
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "a column of the thread"
        )]
        let grown = {
            let t = ease(app.since as f32 / GROW as f32);
            let from = x[came] as f32;
            (from + (x[at] as f32 - from) * t) as usize
        };
        grown
    } else {
        x[at]
    };
    let mut cells: Vec<(char, Color)> = (0..w)
        .map(|i| {
            if i <= lit_to {
                ('\u{2501}', SAFFRON)
            } else {
                ('\u{2500}', HAIRLINE)
            }
        })
        .collect();
    for (i, xi) in x.iter().enumerate() {
        let reached = *xi <= lit_to;
        cells[*xi] = if finished || i < at {
            ('\u{25CF}', SAFFRON)
        } else if i == at && failed {
            ('\u{25CF}', EMBER)
        } else if i == at && reached {
            ('\u{25C6}', GILT)
        } else {
            ('\u{25CB}', DUSK)
        };
    }
    // The install done: one light runs along the whole thread, end to end.
    if finished && app.anim < SHINE {
        #[allow(clippy::cast_precision_loss, reason = "a column of the thread")]
        let pos = ease(app.anim as f32 / SHINE as f32) * (w + 8) as f32 - 4.0;
        for (i, c) in cells.iter_mut().enumerate() {
            #[allow(clippy::cast_precision_loss, reason = "a column of the thread")]
            let d = (i as f32 - pos).abs();
            if d < 1.5 {
                c.1 = LINEN;
            } else if d < 4.0 {
                c.1 = GILT;
            }
        }
    }
    let mut names: Vec<(char, Color)> = vec![(' ', DUSK); w];
    let all = STEPPER.iter().map(|n| n.chars().count() + 2).sum::<usize>() <= w
        && w / STEPPER.len() >= 11;
    for (i, n) in STEPPER.iter().enumerate() {
        if !all && i != at {
            continue;
        }
        let col = if i == at && !finished {
            if failed { AMBER } else { LINEN }
        } else if i < at || finished {
            PARCHMENT
        } else {
            DUSK
        };
        let len = n.chars().count();
        let start = x[i].saturating_sub(len / 2).min(w.saturating_sub(len));
        for (k, ch) in n.chars().enumerate() {
            if let Some(c) = names.get_mut(start + k) {
                *c = (ch, col);
            }
        }
    }
    vec![spans(&cells), spans(&names)]
}

/// Characters with colours as a line, one span per run of a colour.
fn spans(cells: &[(char, Color)]) -> Line<'static> {
    let mut out: Vec<Span<'static>> = Vec::new();
    let mut run = String::new();
    let mut col = None;
    for (ch, c) in cells {
        if col != Some(*c) && !run.is_empty() {
            out.push(Span::styled(
                std::mem::take(&mut run),
                fg(col.unwrap_or(DUSK)),
            ));
        }
        col = Some(*c);
        run.push(*ch);
    }
    if !run.is_empty() {
        out.push(Span::styled(run, fg(col.unwrap_or(DUSK))));
    }
    Line::from(out)
}

/// The card every screen is drawn in.
fn card(title: &str) -> Block<'static> {
    Block::default()
        .borders(Borders::ALL)
        .border_type(BorderType::Rounded)
        .border_style(fg(HAIRLINE).bg(NIGHT))
        .title(Line::from(vec![
            Span::styled(" \u{25C6} ", fg(SAFFRON)),
            Span::styled(format!("{title} "), fg(PARCHMENT)),
        ]))
        .padding(Padding::new(3, 3, 1, 1))
        .style(Style::default().bg(SLATE).fg(IVORY))
}

/// A button: saffron when focused (clay when it erases), a lifted cap
/// in parchment otherwise, so the one Enter presses is plain at a glance.
fn button(label: &str, focused: bool, erases: bool) -> Span<'static> {
    let st = match (focused, erases) {
        (true, true) => Style::default().fg(NIGHT).bg(CLAY),
        (true, false) => Style::default().fg(NIGHT).bg(SAFFRON),
        (false, _) => Style::default().fg(PARCHMENT).bg(LIFT),
    };
    Span::styled(format!("  {label}  "), st)
}

fn buttons(left: &str, right: &str, focus: usize, erases: bool) -> Line<'static> {
    Line::from(vec![
        Span::raw("  "),
        button(left, focus == 0, false),
        Span::raw("    "),
        button(right, focus == 1, erases),
    ])
}

/// The words of a screen as it fades in: dusk, then parchment, then its
/// own colours, one frame each.
fn faded(lines: Vec<Line<'static>>, frame: usize) -> Vec<Line<'static>> {
    let to = match frame {
        0 => DUSK,
        1 => PARCHMENT,
        _ => return lines,
    };
    lines
        .into_iter()
        .map(|l| {
            Line::from(
                l.spans
                    .into_iter()
                    .map(|s| {
                        let st = s.style.fg(to);
                        Span::styled(s.content, st)
                    })
                    .collect::<Vec<_>>(),
            )
        })
        .collect()
}

/// The first line as it is typed in: two characters a frame, the rest
/// still to come.
fn typed(mut lines: Vec<Line<'static>>, frame: usize) -> Vec<Line<'static>> {
    if let Some(first) = lines.first_mut()
        && let [only] = first.spans.as_mut_slice()
    {
        let n = only.content.chars().count();
        let show = (frame * 2 + 2).min(n);
        if show < n {
            let shown: String = only.content.chars().take(show).collect();
            only.content = format!("{shown}{}", " ".repeat(n - show)).into();
        }
    }
    lines
}

/// How the stick's self-check stands, in one quiet line: intact, and
/// whether Simurvan's release key signed it (ADR 0146; the key and the
/// file count are in the log).
fn medium_line(v: &Verdict, tick: usize) -> Line<'static> {
    let spin = ["\u{25D0}", "\u{25D3}", "\u{25D1}", "\u{25D2}"][(tick / 4) % 4];
    let (mark, col, words) = match v {
        Verdict::Good {
            signer: Signer::Release,
            ..
        } => (
            "\u{2022}",
            SAGE,
            "The USB stick is intact and signed by Simurvan's release key".to_owned(),
        ),
        Verdict::Good {
            signer: Signer::Other,
            ..
        } => (
            "!",
            AMBER,
            "The USB stick is intact, but not signed by Simurvan's release key".to_owned(),
        ),
        Verdict::Off => (
            "\u{2022}",
            AMBER,
            "The USB stick was not checked (turned off at start)".to_owned(),
        ),
        Verdict::Checking { done, total } => {
            let pct = if *total == 0 {
                0
            } else {
                done.min(total) * 100 / total
            };
            (
                spin,
                SAFFRON,
                format!("Checking the USB stick \u{00B7} {pct} %"),
            )
        }
        Verdict::Bad { .. } | Verdict::Unavailable { .. } => {
            ("\u{2715}", CLAY, printable(&v.summary()))
        }
    };
    Line::from(vec![
        Span::styled(format!("  {mark}  "), fg(col)),
        Span::styled(words, fg(IVORY)),
    ])
}

/// Whether the summary says the medium's verdict again: when it stops the
/// install, and when another key than the release key signed it (ADR 0146).
fn medium_needs_saying(v: &Verdict) -> bool {
    !v.allows_install()
        || matches!(
            v,
            Verdict::Good {
                signer: Signer::Other,
                ..
            }
        )
}

/// A finding with its mark and name, wrapped under its own column, and
/// what to do about it under that.
fn finding(
    lines: &mut Vec<Line<'static>>,
    (mark, col): (&str, Color),
    name: &str,
    found: &str,
    todo: &str,
    room: usize,
) {
    let name_w = name.chars().count() + 2;
    let indent = name_w + 5;
    let width = room.saturating_sub(indent);
    for (n, piece) in pieces(found, width).into_iter().enumerate() {
        let mut spans = if n == 0 {
            vec![
                Span::styled(format!("  {mark}  "), fg(col)),
                Span::styled(format!("{name:<name_w$}"), fg(IVORY)),
            ]
        } else {
            vec![Span::raw(" ".repeat(indent))]
        };
        spans.push(Span::styled(piece, fg(PARCHMENT)));
        lines.push(Line::from(spans));
    }
    if !todo.is_empty() {
        for piece in pieces(todo, width) {
            lines.push(Line::from(vec![
                Span::raw(" ".repeat(indent)),
                Span::styled(piece, fg(col)),
            ]));
        }
    }
}

/// Frames from Welcome's arrival at which its title, then the line under
/// it, begin to fade in (ADR 0177): as the wave of light leaves the bird.
const TITLE_AT: usize = 14;
const PROMPT_AT: usize = 20;
/// Welcome is as it stays from this frame on.
pub const WELCOME_FRAMES: usize = if simurgh::WAVE_FRAMES > PROMPT_AT + 4 {
    simurgh::WAVE_FRAMES
} else {
    PROMPT_AT + 4
};
/// Welcome's title.
pub const WELCOME: &str = "Welcome to Simurvan";
/// The one line under it.
pub const CONTINUE: &str = "Press Enter to continue";

/// What Welcome must say before anyone goes on (ADR 0177), one line each:
/// a computer that cannot take Simurvan (clay, Enter is held back), and a
/// USB stick whose check found something (clay when it is damaged or could
/// not be read; amber when it is intact but signed by another key, or was
/// not checked). A check that passed, or is still running, says nothing:
/// the summary says the stick's verdict again where Enter begins the
/// install, and an install confirmed during the check waits for it.
pub fn concerns(app: &App) -> Vec<(&'static str, Color)> {
    let mut v = Vec::new();
    if app.checks.iter().any(|c| !c.ok) || !app.hardware.blockers().is_empty() {
        v.push(("This computer is not ready for Simurvan", CLAY));
    }
    match &app.medium {
        Verdict::Bad { .. } | Verdict::Unavailable { .. } => {
            v.push(("The USB stick could not be verified", CLAY));
        }
        Verdict::Good {
            signer: Signer::Other,
            ..
        } => v.push((
            "The USB stick is not signed by Simurvan's release key",
            AMBER,
        )),
        Verdict::Off => v.push(("The USB stick was not checked", AMBER)),
        Verdict::Good { .. } | Verdict::Checking { .. } => {}
    }
    v
}

/// A key as a cap: linen on a lifted slate.
fn cap(k: &str) -> Span<'static> {
    Span::styled(format!(" {k} "), Style::default().fg(LINEN).bg(LIFT))
}

/// One of [`concerns`] as Welcome says it, and where its details are.
fn concern_line((what, col): (&str, Color)) -> Line<'static> {
    Line::from(vec![
        Span::styled(what.to_owned(), fg(col)),
        Span::styled(" \u{2014} press ", fg(DUSK)),
        cap("D"),
        Span::styled(" for details", fg(DUSK)),
    ])
}

/// What D opens on Welcome: every check that failed, every stop in the
/// hardware report with what to do about it, and what the USB stick's
/// check found.
fn welcome_details(app: &App, room: usize) -> Vec<Line<'static>> {
    let mut lines = Vec::new();
    for c in app.checks.iter().filter(|c| !c.ok) {
        finding(
            &mut lines,
            ("\u{2022}", CLAY),
            c.name,
            &printable(&c.detail),
            "",
            room,
        );
    }
    // What the hardware report says stops any install (ADR 0025 decision
    // 3): here, where Enter would begin it.
    for i in app.hardware.blockers() {
        let (name, found) = part(app, &i.what, &i.found);
        finding(
            &mut lines,
            ("\u{2022}", CLAY),
            &name,
            &found,
            &printable(&i.todo),
            room,
        );
    }
    // The stick in words, its key and file count left to the log (ADR
    // 0069, 0146).
    let medium = match &app.medium {
        Verdict::Good {
            signer: Signer::Release,
            ..
        }
        | Verdict::Checking { .. } => None,
        Verdict::Good { .. } => Some((
            AMBER,
            "intact, but not signed by Simurvan's release key: a development build, or one someone else made".to_owned(),
        )),
        Verdict::Off => Some((AMBER, "not checked (turned off at start)".to_owned())),
        Verdict::Bad { .. } | Verdict::Unavailable { .. } => {
            Some((CLAY, printable(&app.medium.summary())))
        }
    };
    if let Some((col, found)) = medium {
        finding(&mut lines, ("\u{2022}", col), "USB stick", &found, "", room);
    }
    lines
}

/// A colour that fades in from night, one step a frame from `at`; none
/// before it.
fn rising(since: usize, at: usize, steps: &[Color]) -> Option<Color> {
    let k = since.checked_sub(at)?;
    steps.get(k.min(steps.len().saturating_sub(1))).copied()
}

/// Welcome (ADR 0177): a title screen, nothing but the Simurgh whole and
/// at rest, its name and how to go on, in the middle of the night. No
/// card, no thread, no key caps: those are the journey's, from Keyboard
/// on. What must be said before going on (a computer that is not ready, a
/// USB stick that did not pass its check) is one quiet line each under
/// that, its details behind D.
#[allow(
    clippy::many_single_char_names,
    reason = "x and y, w and h, and the frame are the usual names here"
)]
fn welcome_screen(f: &mut ratatui::Frame, app: &App) {
    let area = f.area();
    // The arrival plays once, when the installer starts; coming back to
    // Welcome, it is there as it stays.
    let n = if app.came_from == Screen::Welcome && !app.speech {
        app.since
    } else {
        usize::MAX
    };
    // The details in a reading column; the centred lines may use nearly
    // the whole width, so a concern stays one line at 80 columns.
    let col_w = area.width.saturating_sub(4).min(76);
    let under_w = area.width.saturating_sub(2).min(100);
    let mut under: Vec<Line<'static>> = Vec::new();
    if let Some(c) = rising(n, TITLE_AT, &[HAIRLINE, DUSK, PARCHMENT, IVORY, LINEN]) {
        under.push(Line::styled(WELCOME, fg(c)));
    } else {
        under.push(blank());
    }
    under.push(blank());
    let prompt = rising(n, PROMPT_AT, &[HAIRLINE, DUSK]);
    under.push(prompt.map_or_else(blank, |c| Line::styled(CONTINUE, fg(c))));
    // A screen reader reads the screen: the keys the screen does not show
    // are said with it.
    if app.speech {
        under.push(blank());
        under.push(Line::from(vec![
            Span::styled("W", fg(PARCHMENT)),
            Span::styled("  Wi-Fi     ", fg(DUSK)),
            Span::styled("R", fg(PARCHMENT)),
            Span::styled("  repair an installed Simurvan     ", fg(DUSK)),
            Span::styled("Esc", fg(PARCHMENT)),
            Span::styled("  leave", fg(DUSK)),
        ]));
    }
    let said = concerns(app);
    if prompt.is_some() || !said.is_empty() {
        if !said.is_empty() {
            under.push(blank());
        }
        for c in &said {
            under.push(concern_line(*c));
        }
    }
    if let Some(e) = &app.error {
        under.push(blank());
        under.push(Line::styled(printable(e), fg(AMBER)));
    }
    let details = if app.why {
        welcome_details(app, usize::from(col_w))
    } else {
        Vec::new()
    };
    let under_h = rows_of(&under, under_w);
    let details_h = if details.is_empty() {
        0
    } else {
        rows_of(&details, col_w) + 1
    };
    let text_h = under_h + details_h;
    // The bird as large as the screen allows with room to breathe: at most
    // seven tenths of its height, a gap under it, a margin all round.
    let gap: u16 = if area.height >= 30 { 2 } else { 1 };
    let cap_h =
        (area.height.saturating_mul(7) / 10).min(area.height.saturating_sub(text_h + gap + 4));
    // Smaller than its smallest calm size the bird would be crumbs: then
    // the words alone.
    let bird = Simurgh::fitting(area.width.saturating_sub(4), cap_h).filter(|b| b.width() >= 20);
    let bird_h = bird.map_or(0, |b| b.height() + gap);
    let block = bird_h + text_h;
    // A little above the middle, where a title sits.
    let top = area.y + area.height.saturating_sub(block) * 2 / 5;
    let col = centre(area, col_w);
    let mut y = top + bird_h;
    let room = (area.y + area.height).saturating_sub(y);
    let r = Rect {
        y,
        height: under_h.min(room),
        ..centre(area, under_w)
    };
    f.render_widget(
        Paragraph::new(under)
            .alignment(ratatui::layout::Alignment::Center)
            .wrap(Wrap { trim: true }),
        r,
    );
    y += r.height;
    if !details.is_empty() {
        let room = (area.y + area.height).saturating_sub(y + 1);
        f.render_widget(
            Paragraph::new(details).wrap(Wrap { trim: false }),
            Rect {
                y: y + 1,
                height: (details_h - 1).min(room),
                ..col
            },
        );
    }
    let mut c = Canvas::new(area);
    if let Some(b) = bird {
        let x = area.x + (area.width - b.width()) / 2;
        simurgh::arrive(&mut c, b.at(x - area.x, top - area.y), n);
    }
    c.paint(f.buffer_mut(), app.rgb);
    if app.rgb {
        canvas::to_rgb(f.buffer_mut());
    }
}

/// A disk's row in a list: its name and size, then its kernel name
/// (`vda`) dim beside it, never far off at the card's edge.
fn disk_row(d: &Disk, sel: bool, usable: bool) -> Line<'static> {
    let mut head = choice(&disk_map::title(d), sel, usable);
    head.spans.push(Span::styled(
        format!(" {} ", disk_map::tag(d)),
        if sel { fg(DUSK).bg(VEIL) } else { fg(DUSK) },
    ));
    head
}

fn choose_disk(app: &App, lines: &mut Vec<Line<'static>>, room: usize) {
    lines.push(heading("Where should Simurvan go?"));
    lines.push(hint(
        "Choose a disk. Nothing is written until the last screen.",
    ));
    lines.push(blank());
    let map_w = room.saturating_sub(3).min(72);
    for (i, d) in app.disks.iter().enumerate() {
        if i > 0 {
            lines.push(blank());
        }
        let sel = i == app.disk;
        let refused = super::refusal(d, &app.hardware);
        lines.push(disk_row(d, sel, refused.is_none()));
        match refused {
            Some(super::Refusal::Disk(r)) => {
                lines.push(Line::styled(format!("   {}", printable(r)), fg(DUSK)));
                continue;
            }
            // The hardware report refuses this disk (its own health): said
            // here, by its name, where it would be chosen.
            Some(r @ super::Refusal::Hardware(_)) => {
                lines.push(Line::styled(
                    format!("   {}", printable(&r.words())),
                    fg(AMBER),
                ));
            }
            None => {}
        }
        lines.extend(disk_map::map_now(d, map_w, 3));
        for h in &d.held {
            lines.push(Line::styled(
                format!(
                    "   {} on it is in use; erasing this disk stops it",
                    h.what()
                ),
                fg(AMBER),
            ));
        }
    }
    if app.disks.is_empty() {
        lines.push(Line::styled(
            "No disk was found on this computer.",
            fg(AMBER),
        ));
    }
}

/// Why Simurvan cannot go next to what is on `d`, in a few words and in
/// the disk screen's units; `None` when it can, or when there is nothing
/// on the disk to keep (an empty disk is simply used whole).
fn not_beside(d: &Disk) -> Option<String> {
    if d.free_space().is_ok() || d.refused.is_some() {
        return None;
    }
    if let Some(h) = d.held.first() {
        return Some(format!("{} is active on it", h.what()));
    }
    let Some(t) = &d.table else {
        return (!d.parts.is_empty()).then(|| "its partition table could not be read".to_owned());
    };
    let need = disk_map::size(MIN_SIZE);
    Some(if t.label == "gpt" {
        match t.gaps.first() {
            Some(g) => format!(
                "needs {need} free, the most here is {}",
                disk_map::size(g.bytes())
            ),
            None => format!("needs {need} of free space"),
        }
    } else {
        "needs a GPT partition table (this disk is MBR)".to_owned()
    })
}

/// `text` cut to `width` columns with an ellipsis, so it stays one line.
fn one_line(text: &str, width: usize) -> String {
    if text.chars().count() <= width {
        return text.to_owned();
    }
    let mut t: String = text.chars().take(width.saturating_sub(1)).collect();
    t.push('\u{2026}');
    t
}

fn how(app: &App, lines: &mut Vec<Line<'static>>, room: usize) {
    let Some(d) = app.disks.get(app.disk) else {
        return;
    };
    let asking = app.how == HowStep::Way;
    lines.push(Line::styled(
        "How should Simurvan use this disk?",
        fg(if asking { LINEN } else { PARCHMENT }),
    ));
    lines.push(Line::from(vec![
        Span::styled(disk_map::title(d), fg(PARCHMENT)),
        Span::styled(format!("  {}", disk_map::tag(d)), fg(DUSK)),
    ]));
    lines.push(blank());
    for (i, w) in app.ways.iter().enumerate() {
        let t = match w {
            Install::Free => format!(
                "Install next to what is there, in its free space ({})",
                d.free_space()
                    .map(|g| disk_map::size(g.bytes()))
                    .unwrap_or_default()
            ),
            Install::Disk => "Erase the whole disk and use all of it".to_owned(),
        };
        lines.push(choice(
            &one_line(&t, room.saturating_sub(4)),
            i == app.way && asking,
            true,
        ));
    }
    // A way this disk does not offer: a row that cannot be chosen, with
    // its reason on the same line.
    if let Some(why) = not_beside(d) {
        let what = "Install next to what is there";
        let why = one_line(&why, room.saturating_sub(what.chars().count() + 8));
        lines.push(Line::from(vec![
            Span::styled(format!("   {what}"), fg(DUSK)),
            Span::styled("  \u{2014}  ", fg(DUSK)),
            Span::styled(why, fg(DUSK)),
        ]));
    }
    if asking {
        lines.push(blank());
        lines.push(hint(&match app.ways.get(app.way) {
            Some(Install::Free) => "Every partition already on the disk is kept.".to_owned(),
            _ => one_line(
                &format!("Everything on {} is erased.", disk_map::name(d)),
                room,
            ),
        }));
    }
    if app.how != HowStep::Way {
        lines.push(blank());
        lines.push(Line::styled(
            "Encrypt Simurvan?",
            fg(if app.how == HowStep::Encrypt {
                LINEN
            } else {
                PARCHMENT
            }),
        ));
        lines.push(blank());
        for (i, t) in [
            "No",
            "Yes: a passphrase at every start, plus a recovery key",
        ]
        .iter()
        .enumerate()
        {
            lines.push(choice(
                t,
                i == app.encrypt && app.how == HowStep::Encrypt,
                true,
            ));
        }
        match app.hardware.against_encryption() {
            Some(i) => {
                lines.push(hint(&format!("   No is preselected: {}.", i.found)));
                lines.push(hint(&format!("   {}.", i.todo)));
            }
            None => lines.push(hint(
                "   Yes is preselected: a lost laptop then gives nothing away.",
            )),
        }
    }
    if app.how == HowStep::Passphrase {
        lines.push(blank());
        lines.extend(field(
            app,
            "Passphrase",
            &app.pass[0],
            true,
            app.pass_field == 0,
        ));
        lines.extend(field(app, "Again", &app.pass[1], true, app.pass_field == 1));
        lines.push(blank());
        lines.push(hint(
            "At least 8 characters. You type it at every start, on this keyboard.",
        ));
    }
}

/// What each field of *You* is for, said under the fields while it is
/// the one being typed in.
const YOU_HINT: [&str; 5] = [
    "Your name as the login screen shows it.",
    "What you log in as. Your user looks after this computer (sudo).",
    "Typed at the login screen, on this keyboard.",
    "The same password once more.",
    "This computer's name on a network.",
];

fn you(app: &App, lines: &mut Vec<Line<'static>>) {
    lines.push(heading("Who will use this computer?"));
    lines.push(hint("About you, and a name for this computer."));
    lines.push(blank());
    for (i, name) in YOU.iter().enumerate() {
        lines.extend(field(
            app,
            name,
            &app.you[i],
            i == 2 || i == 3,
            i == app.you_field,
        ));
    }
    lines.push(blank());
    lines.push(hint(YOU_HINT.get(app.you_field).copied().unwrap_or("")));
}

/// The rows *Summary* leaves for the Simurgh on a screen of 30 rows or
/// more, so a short screen trims the summary before it loses the bird.
const SUMMARY_BIRD: u16 = 8;

/// Where the summary's rows begin, and how wide their labels are.
const FACT_IN: usize = 2;
const FACT_W: usize = 15;

/// One row of the summary: what, then what was chosen, then (dim) what
/// more there is to say about it when that fits in `room` too.
fn fact(what: &str, value: String, more: &str, room: usize) -> Line<'static> {
    let used = FACT_IN + FACT_W + value.chars().count();
    let mut l = vec![
        Span::raw(" ".repeat(FACT_IN)),
        Span::styled(format!("{what:<FACT_W$}"), fg(PARCHMENT)),
        Span::styled(value, fg(LINEN)),
    ];
    if !more.is_empty() && used + 2 + more.chars().count() <= room {
        l.push(Span::styled(format!("  {more}"), fg(DUSK)));
    }
    Line::from(l)
}

/// A group of the summary: its name in saffron and a hairline to the end
/// of the card.
fn section(name: &str, room: usize) -> Line<'static> {
    Line::from(vec![
        Span::styled(name.to_owned(), fg(SAFFRON)),
        Span::styled(
            format!(
                " {}",
                "\u{2500}".repeat(room.saturating_sub(name.chars().count() + 1))
            ),
            fg(HAIRLINE),
        ),
    ])
}

/// A console keymap as a person names the keyboard (`us` is English
/// (US)); a keymap not listed here keeps its own name.
pub fn keyboard_name(keymap: &str) -> Option<&'static str> {
    Some(match keymap {
        "us" => "English (US)",
        "uk" => "English (UK)",
        "dvorak" => "English (Dvorak)",
        "de" | "de-latin1" | "de-latin1-nodeadkeys" => "German",
        "fr" | "fr-latin1" | "fr-latin9" => "French",
        "es" => "Spanish",
        "it" => "Italian",
        "ru" => "Russian",
        "tr" | "trq" => "Turkish (Q)",
        "trf" => "Turkish (F)",
        "br-abnt2" => "Portuguese (Brazil)",
        "pt-latin1" | "pt-latin9" => "Portuguese",
        "ir" => "Persian",
        "pl" | "pl2" => "Polish",
        "nl" => "Dutch",
        "sv-latin1" | "se-latin1" => "Swedish",
        "no" | "no-latin1" => "Norwegian",
        "dk" | "dk-latin1" => "Danish",
        "fi" => "Finnish",
        "cz" | "cz-qwertz" => "Czech",
        "hu" => "Hungarian",
        "gr" => "Greek",
        "ua" | "ua-utf" => "Ukrainian",
        "jp106" => "Japanese",
        "de_CH-latin1" => "German (Switzerland)",
        "fr_CH" | "fr_CH-latin1" => "French (Switzerland)",
        _ => return None,
    })
}

/// `text` with its first letter a capital.
fn capital(text: &str) -> String {
    let mut c = text.chars();
    c.next()
        .map(|f| f.to_uppercase().chain(c).collect())
        .unwrap_or_default()
}

/// What the hardware report notes that does not stop the install, as one
/// calm line: the note that matters most for the install itself (Wi-Fi,
/// which it may need), and how many more the install log keeps when that
/// fits on the line too.
fn good_to_know(app: &App, room: usize) -> Option<String> {
    let mut notes: Vec<_> = app
        .hardware
        .items
        .iter()
        .filter(|i| i.level == Level::Note && i.what != "encryption")
        .collect();
    notes.sort_by_key(|i| i.what != "wifi");
    let first = notes.first()?;
    let (name, found) = part(app, &first.what, &first.found);
    let said = if first.todo.is_empty() {
        format!("{name}: {found}")
    } else {
        capital(&without_pci_ids(&printable(&first.todo)))
    };
    let more = match notes.len() - 1 {
        0 => String::new(),
        1 => " (one more note is in the install log)".to_owned(),
        n => format!(" ({n} more notes are in the install log)"),
    };
    if said.chars().count() + more.chars().count() + 3 <= room {
        Some(format!("{said}{more}."))
    } else {
        Some(format!("{said}."))
    }
}

/// What the summary leaves out on a short screen, most dispensable first,
/// so that the erase warning and the buttons are always on it.
#[derive(Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
enum Trim {
    Nothing,
    Intro,
    Maps,
    Air,
    Tight,
}

fn summary(app: &App, p: &Plan, lines: &mut Vec<Line<'static>>, room: usize, rows: usize) {
    for t in [
        Trim::Nothing,
        Trim::Intro,
        Trim::Maps,
        Trim::Air,
        Trim::Tight,
    ] {
        let mut l = Vec::new();
        summary_at(app, p, &mut l, room, t);
        let need = usize::from(rows_of(&l, u16::try_from(room).unwrap_or(u16::MAX)));
        if need <= rows || t == Trim::Tight {
            lines.extend(l);
            return;
        }
    }
}

#[allow(clippy::too_many_lines, reason = "the summary, group by group")]
fn summary_at(app: &App, p: &Plan, lines: &mut Vec<Line<'static>>, room: usize, trim: Trim) {
    let a = &p.answers;
    let air = |lines: &mut Vec<Line<'static>>| {
        if trim < Trim::Air {
            lines.push(blank());
        }
    };
    let value_w = room.saturating_sub(FACT_IN + FACT_W);
    // Another disk of the same model and size: which one, by its device
    // and serial (audit RC-3); else its kernel name, dim.
    let which = disk_map::which(&p.disk, &app.disks)
        .map_or_else(|| disk_map::tag(&p.disk).to_owned(), |w| printable(&w));
    if trim < Trim::Intro {
        lines.push(heading(
            "Look it over once more: nothing is written until you install.",
        ));
        lines.push(blank());
    }
    lines.push(section("Storage", room));
    let title = disk_map::title(&p.disk);
    lines.push(fact("Disk", one_line(&title, value_w), &which, room));
    lines.push(fact(
        "Install",
        if p.erases() {
            "Erase the whole disk and use all of it".to_owned()
        } else {
            "Next to what is there, in its free space".to_owned()
        },
        "",
        room,
    ));
    lines.push(if a.encrypt {
        fact(
            "Encryption",
            "On".to_owned(),
            "passphrase at start-up, recovery key at the end",
            room,
        )
    } else {
        fact("Encryption", "Off".to_owned(), "", room)
    });
    if trim < Trim::Maps {
        lines.push(blank());
        let map_w = room.saturating_sub(FACT_IN + FACT_W + 2).min(64);
        lines.extend(disk_map::before_after(p, map_w, FACT_IN, FACT_W));
    }
    air(lines);
    lines.push(section("You", room));
    if !a.fullname.is_empty() {
        lines.push(fact("Full name", one_line(&a.fullname, value_w), "", room));
    }
    lines.push(fact(
        "Username",
        format!(
            "{} (administrator)",
            one_line(&a.username, value_w.saturating_sub(16))
        ),
        "",
        room,
    ));
    air(lines);
    lines.push(section("This computer", room));
    lines.push(fact(
        "Computer name",
        one_line(&a.hostname, value_w),
        "",
        room,
    ));
    let zone = app
        .zones
        .iter()
        .find(|z| z.zone == a.timezone)
        .map_or_else(|| a.timezone.clone(), Zone::label);
    lines.push(fact("Time zone", one_line(&zone, value_w), "", room));
    lines.push(fact(
        "Keyboard",
        keyboard_name(&a.keymap).map_or_else(|| a.keymap.clone(), str::to_owned),
        "",
        room,
    ));
    lines.push(blank());
    if p.erases() {
        // One line, the disk by its name: shorter words when a long model
        // name would not fit.
        let full = format!("Everything on {title} ({which}) will be erased.");
        let short = format!(
            "Everything on this disk ({}, {}) will be erased.",
            disk_map::tag(&p.disk),
            disk_map::size(p.disk.size)
        );
        let said = if full.chars().count() <= room {
            full
        } else {
            one_line(&short, room)
        };
        lines.push(Line::styled(said, fg(CLAY)));
    } else {
        lines.push(Line::styled(
            one_line(
                &format!("Nothing else on {} is changed.", disk_map::name(&p.disk)),
                room,
            ),
            fg(SAGE),
        ));
    }
    if p.erases() {
        for h in &p.disk.held {
            lines.push(Line::styled(
                format!(
                    "{} on it is in use: it is stopped and erased with the disk.",
                    capital(h.what())
                ),
                fg(AMBER),
            ));
        }
    }
    for w in p.warnings_naming(|_| "Its BitLocker partition".to_owned()) {
        lines.push(Line::styled(printable(&w), fg(AMBER)));
    }
    if let Some(note) = good_to_know(app, room) {
        lines.push(Line::from(vec![
            Span::styled("\u{2022} ", fg(FIRUZE)),
            Span::styled(note, fg(PARCHMENT)),
        ]));
    }
    if trim < Trim::Tight {
        lines.push(blank());
    }
    if app.pending.is_some() {
        lines.push(Line::styled(
            "Confirmed. The install begins as soon as the USB stick's check is done.",
            fg(SAFFRON),
        ));
        lines.push(medium_line(&app.medium, app.tick));
        lines.push(hint("Any key but Enter takes it back."));
        return;
    }
    // ADR 0146: a medium another key signed is said again here, where
    // Enter begins the install.
    if medium_needs_saying(&app.medium) {
        lines.push(medium_line(&app.medium, app.tick));
        air(lines);
    }
    lines.push(buttons(
        "\u{2039} Change something",
        "Install Simurvan",
        app.focus,
        false,
    ));
}

/// A hardware report's row as the screen says it: the part in words, and a
/// disk by its name and size inside the finding. The device path, kernel
/// module names and PCI ids stay in the log (`log_begins`).
fn part(app: &App, what: &str, found: &str) -> (String, String) {
    let found = without_pci_ids(&printable(found));
    if let Some(path) = what.strip_prefix("disk ") {
        let found = match app.disks.iter().find(|d| d.path == path) {
            Some(d) if d.model.as_deref().is_some_and(|m| !m.trim().is_empty()) => {
                format!("{}: {found}", disk_map::title(d))
            }
            Some(d) => format!("{}: {found}", disk_map::size(d.size)),
            None => found,
        };
        return ("Disk".to_owned(), found);
    }
    match what {
        "gpu" => ("Graphics".to_owned(), found),
        "wifi" => ("Wi-Fi".to_owned(), found),
        "secure boot" => ("Secure Boot".to_owned(), found),
        "bluetooth" => ("Bluetooth".to_owned(), found),
        // The keyboard's kernel modules (atkbd, i8042) say nothing to a
        // person; whether it can type the passphrase is the encryption row.
        "keyboard" if found == "none found" => ("Keyboard".to_owned(), found),
        "keyboard" => ("Keyboard".to_owned(), "found".to_owned()),
        other => (capital(other), found),
    }
}

/// `text` without PCI vendor:device ids (`[1234:1111]`), and without the
/// brackets left empty around one.
fn without_pci_ids(text: &str) -> String {
    let is_id = |w: &str| {
        let w = w.trim_start_matches('(').trim_end_matches([')', ',', ':']);
        w.strip_prefix('[')
            .and_then(|w| w.strip_suffix(']'))
            .and_then(|w| w.split_once(':'))
            .is_some_and(|(v, d)| {
                [v, d]
                    .iter()
                    .all(|p| p.len() == 4 && p.bytes().all(|b| b.is_ascii_hexdigit()))
            })
    };
    text.split(' ')
        .filter(|w| !is_id(w))
        .collect::<Vec<_>>()
        .join(" ")
}

/// `s` broken at spaces into pieces of at most `width` columns (a word
/// longer than that is cut, so nothing runs past the card).
fn pieces(s: &str, width: usize) -> Vec<String> {
    let width = width.max(1);
    let mut out: Vec<String> = Vec::new();
    let mut cur = String::new();
    for word in s.split_whitespace() {
        let mut word: Vec<char> = word.chars().collect();
        while word.len() > width {
            if !cur.is_empty() {
                out.push(std::mem::take(&mut cur));
            }
            out.push(word.drain(..width).collect());
        }
        let word: String = word.into_iter().collect();
        let len = cur.chars().count();
        if len > 0 && len + 1 + word.chars().count() > width {
            out.push(std::mem::take(&mut cur));
        }
        if !cur.is_empty() {
            cur.push(' ');
        }
        cur.push_str(&word);
    }
    if !cur.is_empty() || out.is_empty() {
        out.push(cur);
    }
    out
}

/// The question over the summary, before anything is written.
fn are_you_sure(frame: &mut ratatui::Frame, app: &App, plan: &Plan, over: Rect, focus: usize) {
    let disk = disk_map::title(&plan.disk);
    let mut lines = vec![if plan.erases() {
        Line::styled(format!("Erase {disk} and install Simurvan?"), fg(LINEN))
    } else {
        Line::styled(
            format!("Install Simurvan in the free space on {disk}?"),
            fg(LINEN),
        )
    }];
    // Its name is another disk's too: the last screen before an erase
    // says which one, on a line of its own (audit RC-3).
    if let Some(w) = disk_map::which(&plan.disk, &app.disks) {
        lines.push(text(&format!("It is {}.", printable(&w))));
        lines.push(text("Another disk here has the same name and size."));
    }
    lines.push(text(if plan.erases() {
        "Everything on it is lost. This cannot be undone."
    } else {
        "Every other partition stays as it is."
    }));
    lines.push(blank());
    let erase = if plan.erases() {
        "Erase and install"
    } else {
        "Install"
    };
    lines.push(buttons("Go back", erase, focus, plan.erases()));
    if let Some(error) = &app.error {
        lines.push(blank());
        lines.push(Line::styled(printable(error), fg(AMBER)));
    }
    let width = over.width.min(74);
    let height = u16::try_from(lines.len())
        .unwrap_or(8)
        .saturating_add(4)
        .min(over.height);
    let area = Rect {
        x: over.x + (over.width - width) / 2,
        y: over.y + over.height.saturating_sub(height) / 2,
        width,
        height,
    };
    frame.render_widget(Clear, area);
    frame.render_widget(
        Paragraph::new(lines)
            .block(card("Are you sure?"))
            .wrap(Wrap { trim: false }),
        area,
    );
}

/// *Installing* (and a stopped install's *Done*): one bar for the whole
/// install, the six stages, how long it has taken and, once the pace is
/// known, about how long is left.
fn installing(app: &App, lines: &mut Vec<Line<'static>>, room: usize) {
    let failed = matches!(app.outcome, Some(Err(_)));
    let est = app.estimate();
    let bar_w = room.saturating_sub(4).clamp(10, 64);
    let filled = usize::from(est.permille) * bar_w / 1000;
    lines.push(Line::from(vec![
        Span::raw("  "),
        Span::styled(
            "\u{2501}".repeat(filled),
            fg(if failed { EMBER } else { SAFFRON }),
        ),
        Span::styled("\u{2501}".repeat(bar_w - filled), fg(HAIRLINE)),
    ]));
    let mut when = Vec::new();
    if let Some(t) = app.began.filter(|_| app.outcome.is_none()) {
        when.push(Span::styled(
            format!("  {}", fmt_secs(t.elapsed().as_secs())),
            fg(PARCHMENT),
        ));
        if let Some(left) = est.left {
            when.push(Span::styled(
                format!("   \u{00B7}   {}", fmt_left(left)),
                fg(IVORY),
            ));
        }
    }
    lines.push(Line::from(when));
    lines.push(blank());
    let spin = ["\u{25D0}", "\u{25D3}", "\u{25D1}", "\u{25D2}"][(app.tick / 4) % 4];
    let mut first = 0;
    for (name, last) in STAGES {
        let here = app.step.is_some_and(|s| (first..=last).contains(&s));
        let done = app.done_steps > last || app.outcome == Some(Ok(()));
        let (mark, mark_st, name_st) = if done {
            ("\u{2713}", fg(SAGE), fg(PARCHMENT))
        } else if here && failed {
            ("\u{2715}", fg(AMBER), fg(AMBER))
        } else if here {
            (spin, fg(SAFFRON), fg(LINEN))
        } else {
            ("\u{00B7}", fg(DUSK), fg(DUSK))
        };
        lines.push(Line::from(vec![
            Span::styled(format!("  {mark}  "), mark_st),
            Span::styled(name.to_owned(), name_st),
        ]));
        first = last + 1;
    }
    lines.push(blank());
    if let Some(Err(e)) = &app.outcome {
        lines.push(Line::styled("The install stopped.", fg(AMBER)));
        lines.push(Line::styled(printable(e), fg(IVORY)));
        lines.push(Line::styled(app.what_changed().to_owned(), fg(PARCHMENT)));
        lines.push(Line::styled(
            format!("Everything it did, line by line: {INSTALL_LOG}"),
            fg(PARCHMENT),
        ));
        lines.push(hint(if app.ran.is_some() {
            "Press R to run the same install again, or Enter to leave the installer."
        } else {
            "Press Enter to leave the installer."
        }));
    }
}

/// The details view: the newest lines that fit, commands in saffron.
fn log_lines(app: &App, area: Rect) -> Vec<Line<'static>> {
    let rows = usize::from(area.height.saturating_sub(4));
    let room = usize::from(area.width.saturating_sub(8));
    let skip = app.log.len().saturating_sub(rows);
    app.log
        .iter()
        .skip(skip)
        .map(|l| {
            let col = if l.starts_with("$ ") {
                SAFFRON
            } else {
                PARCHMENT
            };
            Line::styled(fit(l, room), fg(col))
        })
        .collect()
}

/// *Done* after a finished install: that Simurvan is installed and how
/// long it took (the time in gold), one quiet line of what was made, the
/// recovery key when there is one, and how to leave. `height` is the rows
/// the card may take under the bird where it rests, so the bird comes back
/// to exactly where it took off from; the key's QR code only where it fits.
fn done(app: &App, lines: &mut Vec<Line<'static>>, height: u16, room: usize) {
    lines.push(Line::from(vec![
        Span::styled("Simurvan installed in ".to_owned(), fg(LINEN)),
        Span::styled(
            app.finished_in
                .map_or_else(|| "a moment".to_owned(), fmt_clock),
            fg(SAFFRON),
        ),
    ]));
    if let Some(made) = made(app) {
        lines.push(Line::styled(made, fg(PARCHMENT)));
    }
    lines.push(blank());
    if let Some(k) = &app.recovery {
        let typed = format!(
            "{}{}",
            app.key_back,
            "_".repeat(6usize.saturating_sub(app.key_back.len()))
        );
        let words = [
            Line::styled(
                "Your recovery key: write it down now, it is shown only here.",
                fg(AMBER),
            ),
            Line::styled(k.clone(), fg(SAFFRON)),
            text("Forgot the passphrase? Type this at its prompt, dashes included."),
            blank(),
            Line::styled(format!("Its last 6 digits, typed back: {typed}"), fg(AMBER)),
        ];
        let qr = qr_rows(k);
        let qr_w = qr.first().map_or(0, |r| r.chars().count());
        let words_w = words.iter().map(Line::width).max().unwrap_or(0);
        // Beside the words where the card is wide enough and the QR code
        // would not fit under them (the bird keeps its place above).
        let stacked = usize::from(height) >= lines.len() + words.len() + qr.len() + 3 + 4;
        let beside = !qr.is_empty()
            && !stacked
            && room >= words_w + 3 + qr_w
            && usize::from(height) >= lines.len() + qr.len() + 3 + 4;
        if beside {
            let top = (qr.len().saturating_sub(words.len())) / 2;
            for (i, r) in qr.into_iter().enumerate() {
                let mut spans: Vec<Span<'static>> = i
                    .checked_sub(top)
                    .and_then(|j| words.get(j))
                    .map(|l| {
                        l.spans
                            .iter()
                            .map(|s| s.clone().patch_style(l.style))
                            .collect()
                    })
                    .unwrap_or_default();
                let w: usize = spans.iter().map(Span::width).sum();
                spans.push(Span::raw(" ".repeat(room - qr_w - w)));
                spans.push(Span::styled(r, fg(IVORY)));
                lines.push(Line::from(spans));
            }
            lines.push(blank());
        } else {
            let [warn, key, forgot, gap, back] = words;
            lines.extend([warn, key, forgot, gap]);
            if !qr.is_empty() && stacked {
                for r in qr {
                    lines.push(Line::styled(r, fg(IVORY)));
                }
                lines.push(blank());
            }
            lines.push(back);
            lines.push(blank());
        }
    }
    let leave = match (&app.closed, app.reboot) {
        (Some(Err(e)), _) => {
            lines.push(Line::styled(
                format!("Its disk could not be let go of yet: {}", printable(e)),
                fg(AMBER),
            ));
            if app.reboot {
                "Leave the USB stick in and press Enter to restart; take it out when the screen goes dark."
            } else {
                "Press Enter to return to the shell."
            }
        }
        (_, true) => "Remove the USB stick, then press Enter to start your new system.",
        (_, false) => "Press Enter to return to the shell.",
    };
    lines.push(text(leave));
}

/// What was made, in one quiet line from the plan: the disk, encrypted
/// when it is, and who on which computer (no secret).
fn made(app: &App) -> Option<String> {
    let p = app
        .ran
        .as_ref()
        .map(simurvan_install_core::plan::Confirmed::plan)
        .or(app.plan.as_ref())?;
    let a = &p.answers;
    let mut parts = vec![disk_map::title(&p.disk)];
    if a.encrypt {
        parts.push("encrypted".to_owned());
    }
    if !a.username.is_empty() && !a.hostname.is_empty() {
        parts.push(format!("{}@{}", a.username, a.hostname));
    }
    Some(printable(&parts.join(" \u{00B7} ")))
}

/// How long the install took, as a clock reads it: `0:45`, `2:07`,
/// `12:03`, and from an hour `1:02:09`.
pub fn fmt_clock(s: u64) -> String {
    if s >= 3600 {
        format!("{}:{:02}:{:02}", s / 3600, s / 60 % 60, s % 60)
    } else {
        format!("{}:{:02}", s / 60, s % 60)
    }
}

/// Frames after the bird is home before the words begin (the light runs
/// through it first).
const WORDS_AT: usize = 12;

/// *Done*'s words coming in `settle` frames after the bird is home: the
/// first line typed in (three characters every two frames), then the
/// line of what was made, then the rest, each fading in over a few frames;
/// the card's rows stay as they will be, so nothing moves.
pub fn reveal(mut lines: Vec<Line<'static>>, settle: usize) -> Vec<Line<'static>> {
    let typed = settle.saturating_sub(WORDS_AT) * 3 / 2;
    let head_len = lines.first().map_or(0, Line::width);
    let second = WORDS_AT + head_len * 2 / 3 + 3;
    let rest = second + 6;
    for (i, l) in lines.iter_mut().enumerate() {
        if i == 0 {
            let mut left = typed;
            for s in &mut l.spans {
                let n = s.content.chars().count();
                if left < n {
                    let shown: String = s.content.chars().take(left).collect();
                    s.content = format!("{shown}{}", " ".repeat(n - left)).into();
                }
                left = left.saturating_sub(n);
            }
            continue;
        }
        let from = if i == 1 { second } else { rest };
        let to = match settle.checked_sub(from).map(|f| f / 3) {
            None => None,
            Some(0) => Some(DUSK),
            Some(1) => Some(PARCHMENT),
            Some(_) => continue,
        };
        for s in &mut l.spans {
            s.style = match to {
                Some(c) => s.style.fg(c),
                None => s.style.fg(SLATE).bg(SLATE),
            };
            if to.is_none() {
                s.content = " ".repeat(s.content.chars().count()).into();
            }
        }
    }
    lines
}

/// Frames *Done*'s words take to come in after the bird is home (the
/// longest first line included).
pub const WORDS_FRAMES: usize = WORDS_AT + 22 + 3 + 6 + 9;

fn wifi(app: &App, lines: &mut Vec<Line<'static>>, list_h: usize) {
    let Some(w) = &app.wifi else { return };
    let busy = match w.pending {
        Some(WAction::Scan) => Some("Looking for Wi-Fi networks\u{2026}".to_owned()),
        Some(WAction::Connect) => w
            .nets
            .get(w.sel)
            .map(|n| format!("Joining {}\u{2026}", n.name)),
        None => None,
    };
    if let Some(b) = busy {
        lines.push(Line::styled(b, fg(SAFFRON)));
        return;
    }
    if w.station.is_none() {
        lines.push(text(
            "No Wi-Fi device is working on this computer (or it is switched off).",
        ));
        lines.push(hint(
            "A cable works without any setup. The install itself needs no network.",
        ));
        return;
    }
    lines.push(text(
        "Join Wi-Fi. The install needs none; the new system knows it from its first start.",
    ));
    if let Some(j) = &w.joined {
        lines.push(Line::styled(format!("Joined {j}."), fg(SAGE)));
    }
    lines.push(blank());
    if w.nets.is_empty() {
        lines.push(hint("No networks seen. R looks again."));
    }
    let start = w.sel.saturating_sub(list_h.saturating_sub(1));
    for (i, n) in w.nets.iter().enumerate().skip(start).take(list_h) {
        let lock = match n.kind.as_str() {
            "open" => "open",
            "psk" => "passphrase",
            _ => "not here",
        };
        let state = if n.connected {
            "  connected"
        } else if n.known {
            "  known"
        } else {
            ""
        };
        let sel = i == w.sel;
        let mut row = choice(&format!("{:<32} {lock}{state}", n.name), sel, true);
        // The signal as four thin bars, the lit ones in saffron.
        let on_row = |st: Style| if sel { st.bg(VEIL) } else { st };
        let bars = (0..4).map(|b| {
            let lit = b < n.bars();
            Span::styled("\u{258C}", on_row(fg(if lit { SAFFRON } else { HAIRLINE })))
        });
        row.spans.splice(
            1..1,
            bars.chain([Span::styled("  ", on_row(Style::default()))]),
        );
        lines.push(row);
    }
    if let (Some(t), Some(n)) = (&w.typing, w.nets.get(w.sel)) {
        lines.push(blank());
        lines.extend(field(
            app,
            &format!("Passphrase for {}", n.name),
            t,
            true,
            true,
        ));
    }
}

/// What *Repair* says while it works.
fn busy_line(a: &RAction) -> String {
    match a {
        RAction::Find => "Looking for an installed Simurvan\u{2026}".to_owned(),
        RAction::Open => "Opening it\u{2026}".to_owned(),
        RAction::List => "Reading its snapshots\u{2026}".to_owned(),
        RAction::Run(j) => format!("{}\u{2026}", j.label()),
        RAction::Close => "Closing it\u{2026}".to_owned(),
    }
}

fn repair(app: &App, lines: &mut Vec<Line<'static>>, list_h: usize) {
    let Some(r) = &app.rescue else { return };
    if let Some(what) = r.pending.as_ref().map(busy_line) {
        lines.push(Line::styled(what, fg(SAFFRON)));
        return;
    }
    match r.stage {
        // Disks that could not be read (the error says why) are not disks
        // with no Simurvan on them (audit RX-IN-9).
        RStage::Pick if r.found.is_empty() && app.error.is_some() => {
            lines.push(text("Nothing can be offered to repair."));
            lines.push(hint("Esc goes back."));
        }
        RStage::Pick if r.found.is_empty() => {
            lines.push(text(
                "No installed Simurvan was found on this computer's disks.",
            ));
            lines.push(hint("Esc goes back; Enter on Welcome installs it."));
        }
        RStage::Pick => {
            lines.push(text(
                "Which installed Simurvan? Nothing is changed until you choose what to do.",
            ));
            lines.push(blank());
            for (i, f) in r.found.iter().enumerate() {
                let what = format!(
                    "{}  on {}{}",
                    f.root,
                    f.disk,
                    if f.encrypted { "  (encrypted)" } else { "" }
                );
                lines.push(choice(&what, i == r.sel, true));
            }
        }
        RStage::Unlock => {
            let f = r.found.get(r.sel);
            lines.push(text(&format!(
                "{} is encrypted. Its passphrase, or its recovery key with the dashes:",
                f.map_or("", |f| f.root.as_str())
            )));
            lines.push(blank());
            lines.extend(field(app, "Passphrase", &r.secret, true, true));
        }
        RStage::Menu => {
            lines.push(text(
                "It is open at /mnt. What should be done? Each one is the system's own tool, and going back keeps the current system.",
            ));
            lines.push(blank());
            for (i, t) in RESCUE_MENU.iter().enumerate() {
                lines.push(choice(t, i == r.menu, true));
            }
            if r.armed == Some(rescue::Job::Factory) {
                lines.push(blank());
                lines.push(Line::styled(
                    "Enter again: from the next start, the system is as it was installed. The current one is kept and can be brought back.",
                    fg(AMBER),
                ));
            }
        }
        RStage::Snapshots => {
            lines.push(text(
                "Which snapshot should the system be from the next start? Newest first.",
            ));
            lines.push(blank());
            let start = r.snap.saturating_sub(list_h.saturating_sub(1));
            for (i, (_, l)) in r.snaps.iter().enumerate().skip(start).take(list_h) {
                lines.push(choice(l, i == r.snap, true));
            }
            if let Some(rescue::Job::Rollback(n)) = r.armed {
                lines.push(blank());
                lines.push(Line::styled(
                    format!("Enter again: snapshot {n} from the next start. The current system is kept and can be brought back."),
                    fg(AMBER),
                ));
            }
        }
        RStage::Result => {
            for (i, l) in r.out.iter().enumerate().take(list_h + 10) {
                lines.push(Line::styled(
                    l.clone(),
                    fg(if i == 0 { FIRUZE } else { PARCHMENT }),
                ));
            }
        }
    }
}

/// The keys this screen takes, as `(key, what it does)`.
pub(super) fn keys(app: &App) -> Vec<(&'static str, &'static str)> {
    let ok = app.outcome == Some(Ok(()));
    let failed = matches!(app.outcome, Some(Err(_)));
    match app.screen {
        // Welcome shows no key caps (ADR 0177): Enter is in its words, W,
        // R and Esc work unshown (and a screen reader hears them).
        Screen::Welcome => Vec::new(),
        Screen::Wifi if app.wifi.as_ref().is_some_and(|w| w.typing.is_some()) => {
            vec![("Enter", "join"), ("Esc", "back")]
        }
        Screen::Wifi => vec![
            ("\u{2191}\u{2193}", "choose"),
            ("Enter", "join"),
            ("R", "look again"),
            ("Esc", "back"),
        ],
        Screen::Rescue => match app.rescue.as_ref().map(|r| r.stage) {
            Some(RStage::Unlock) => vec![("Enter", "open it"), ("Esc", "back")],
            Some(RStage::Menu) => vec![
                ("\u{2191}\u{2193}", "choose"),
                ("Enter", "do it"),
                ("Esc", "close it"),
            ],
            Some(RStage::Result) => vec![("Enter", "back to the list")],
            _ => vec![
                ("\u{2191}\u{2193}", "choose"),
                ("Enter", "this one"),
                ("Esc", "back"),
            ],
        },
        Screen::Disk => vec![
            ("\u{2191}\u{2193}", "choose"),
            ("Enter", "this disk"),
            ("Esc", "back"),
        ],
        Screen::How if app.how == HowStep::Passphrase => vec![
            ("type", "the passphrase"),
            ("\u{2191}\u{2193}", "move"),
            ("Enter", "next"),
            ("Esc", "back"),
        ],
        Screen::You => vec![
            ("type", "to fill in"),
            ("\u{2191}\u{2193}", "move"),
            ("Enter", "next"),
            ("Esc", "back"),
        ],
        Screen::How => vec![
            ("\u{2191}\u{2193}", "choose"),
            ("Enter", "this one"),
            ("Esc", "back"),
        ],
        Screen::Keyboard | Screen::Region => vec![
            ("type", "to search"),
            ("\u{2191}\u{2193}", "choose"),
            ("Enter", "this one"),
            ("Esc", "back"),
        ],
        Screen::Summary if app.pending.is_some() => vec![("any key", "take it back")],
        Screen::Summary => vec![
            ("\u{2190} \u{2192}", "move"),
            ("Enter", "choose"),
            ("Esc", "back"),
        ],
        Screen::Installing if app.details => vec![("Enter", "hide the details")],
        Screen::Installing => vec![("Enter", "show the details")],
        Screen::Done if !app.settled() && !failed => vec![("any key", "skips")],
        Screen::Done if app.recovery.is_some() && ok => {
            vec![("0-9", "the key's last 6 digits"), ("Enter", "go on")]
        }
        Screen::Done if app.reboot && ok => vec![("Enter", "restart")],
        Screen::Done if failed => {
            let mut k = Vec::new();
            if app.ran.is_some() {
                k.push(("R", "try again"));
            }
            if !app.log.is_empty() {
                k.push((
                    "D",
                    if app.hide_log {
                        "show the details"
                    } else {
                        "hide the details"
                    },
                ));
            }
            k.push(("Enter", "leave"));
            k
        }
        Screen::Done => vec![("Enter", "finish")],
    }
}

/// The key caps along the bottom, in the middle.
fn footer(app: &App, width: u16) -> Line<'static> {
    let mut spans = Vec::new();
    for (i, (k, what)) in keys(app).into_iter().enumerate() {
        if i > 0 {
            spans.push(Span::raw("    "));
        }
        spans.push(Span::styled(
            format!(" {k} "),
            Style::default().fg(LINEN).bg(LIFT),
        ));
        spans.push(Span::styled(format!(" {what}"), fg(PARCHMENT)));
    }
    let w: usize = spans.iter().map(Span::width).sum();
    let pad = usize::from(width).saturating_sub(w) / 2;
    spans.insert(0, Span::raw(" ".repeat(pad.max(2))));
    Line::from(spans)
}

fn centre(r: Rect, width: u16) -> Rect {
    let w = width.min(r.width);
    Rect {
        x: r.x + (r.width - w) / 2,
        width: w,
        ..r
    }
}

/// Rows `lines` take in `width` columns, a wrapped line one more (words
/// break before the last column).
fn rows_of(lines: &[Line<'_>], width: u16) -> u16 {
    let w = usize::from(width).max(1);
    let n: usize = lines
        .iter()
        .map(|l| {
            let r = l.width().max(1).div_ceil(w);
            if r > 1 { r + 1 } else { r }
        })
        .sum();
    u16::try_from(n).unwrap_or(u16::MAX)
}

/// The card's title for the screen.
fn title(app: &App) -> &'static str {
    match app.screen {
        Screen::Welcome => "Simurvan",
        Screen::Keyboard => "Keyboard",
        Screen::Disk => "Disk",
        Screen::How => "How",
        Screen::You => "You",
        Screen::Region => "Time zone",
        Screen::Summary => "Summary",
        Screen::Installing => "Installing Simurvan",
        Screen::Done if matches!(app.outcome, Some(Err(_))) => "Stopped",
        Screen::Done => "Done",
        Screen::Rescue => "Repair",
        Screen::Wifi => "Wi-Fi",
    }
}

/// What the current screen says inside its card, `room` columns wide.
fn screen_lines(
    app: &App,
    room: usize,
    list_h: usize,
    height: u16,
    failed: bool,
    screen_h: u16,
) -> Vec<Line<'static>> {
    let mut lines: Vec<Line<'static>> = Vec::new();
    match app.screen {
        // Welcome draws itself ([`welcome_screen`]).
        Screen::Welcome => {}
        Screen::Keyboard => {
            lines.push(heading("Which keyboard do you type on?"));
            lines.push(hint(
                "It works as soon as you choose it, so the passphrase and password are typed as they will be at every start.",
            ));
            lines.push(blank());
            lines.extend(picker_lines(
                app,
                &app.map,
                &|i| app.maps.get(i).cloned().unwrap_or_default(),
                list_h,
            ));
        }
        Screen::Disk => choose_disk(app, &mut lines, room),
        Screen::How => how(app, &mut lines, room),
        Screen::You => you(app, &mut lines),
        Screen::Region => {
            lines.push(heading("Where are you?"));
            lines.push(hint("Type a country or a city: the clock follows it."));
            lines.push(blank());
            lines.extend(picker_lines(
                app,
                &app.zone,
                &|i| app.zones.get(i).map(Zone::label).unwrap_or_default(),
                list_h,
            ));
        }
        Screen::Summary => {
            if let Some(p) = &app.plan {
                // The rows under the thread, less a small Simurgh's above it
                // where the screen is tall enough for one.
                let bird = if screen_h >= 30 { SUMMARY_BIRD } else { 0 };
                let rows = screen_h.saturating_sub(9 + bird);
                summary(app, p, &mut lines, room, usize::from(rows));
            }
        }
        Screen::Installing => installing(app, &mut lines, room),
        Screen::Done if failed => installing(app, &mut lines, room),
        Screen::Done => done(app, &mut lines, height, room),
        Screen::Rescue => repair(app, &mut lines, list_h),
        Screen::Wifi => wifi(app, &mut lines, list_h),
    }
    if let Some(e) = app.error.as_ref().filter(|_| app.sure.is_none()) {
        lines.push(blank());
        lines.push(Line::styled(printable(e), fg(AMBER)));
    }
    lines
}

/// How wide the bird may be: one size on every screen of the journey, a
/// third of the screen's height at most, so it stays where it is from step
/// to step, *Done* included (it comes back to where it took off from).
const BIRD_CAP: u16 = 48;

/// Where everything goes on a screen.
#[derive(Debug, Clone, Copy)]
struct Places {
    bird: Option<(Simurgh, u16, u16)>,
    thread: Option<Rect>,
    card: Rect,
    log: Option<Rect>,
}

/// The screen laid out: the bird, the thread, the card holding `need`
/// rows and, when shown, the details under it, from the top down.
fn places(app: &App, area: Rect, need: u16, show_log: bool, cap: u16) -> Places {
    let wide = card_w(app)
        .min(area.width.saturating_sub(2))
        .max(area.width.min(20));
    let body = Rect {
        height: area.height.saturating_sub(2),
        ..area
    };
    let cw = CARD_W
        .min(body.width.saturating_sub(2))
        .max(body.width.min(20));
    let col = centre(body, cw);
    let steps_shown = !matches!(app.screen, Screen::Rescue | Screen::Wifi);
    let thread_h: u16 = if steps_shown { 3 } else { 0 };
    let log_min: u16 = if show_log { 8 } else { 0 };
    let spare = body
        .height
        .saturating_sub(need + thread_h + log_min)
        .saturating_sub(2);
    let usual = Simurgh::fitting(cap.min(body.width), body.height / 3);
    let bird = usual
        .filter(|b| b.height() <= spare)
        .or_else(|| Simurgh::fitting(cap.min(body.width), spare));
    let bird_h = bird.map_or(0, |b| b.height() + 1);
    // From the top, so the bird and the thread stay put from screen to
    // screen and only the card below changes.
    let top = body.y + u16::from(bird.is_some() && body.height > 30);
    let bird = bird.map(|b| (b, body.x + (body.width - b.width()) / 2, top));
    let mut y = top + bird_h;
    let thread = steps_shown.then(|| {
        let r = Rect {
            x: col.x + 2,
            y,
            width: col.width.saturating_sub(4),
            height: 2,
        };
        y += thread_h;
        r
    });
    let room_h = (body.y + body.height).saturating_sub(y);
    let (card, log) = if show_log {
        let card_h = need.min(room_h.saturating_sub(6));
        let card = Rect {
            y,
            height: card_h,
            ..centre(body, wide)
        };
        let log = Rect {
            y: y + card_h,
            height: room_h - card_h,
            ..centre(body, wide)
        };
        (card, Some(log))
    } else {
        (
            Rect {
                y,
                height: need.min(room_h),
                ..centre(body, wide)
            },
            None,
        )
    };
    Places {
        bird,
        thread,
        card,
        log,
    }
}

/// The install's card opening out into *Done*'s (`to`) over the first
/// frames after a finished install, eased.
fn opening(app: &App, area: Rect, to: Rect) -> Rect {
    let w = CARD_W
        .min(area.width.saturating_sub(2))
        .max(area.width.min(20));
    let mut l = Vec::new();
    installing(app, &mut l, usize::from(w.saturating_sub(8)));
    let from_h = rows_of(&l, w.saturating_sub(8)).saturating_add(4);
    #[allow(
        clippy::cast_precision_loss,
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "a frame count and a few cells"
    )]
    let t = ease(app.anim as f32 / CARD_GROW as f32);
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "between two widths or heights of the screen"
    )]
    let lerp = |a: u16, b: u16| (f32::from(a) + (f32::from(b) - f32::from(a)) * t).round() as u16;
    let width = lerp(w.min(to.width), to.width);
    Rect {
        x: area.x + (area.width - width) / 2,
        y: to.y,
        width,
        height: lerp(from_h.min(to.height), to.height),
    }
}

/// Draw the current screen.
pub fn draw(f: &mut ratatui::Frame, app: &App) {
    let area = f.area();
    f.render_widget(Block::default().style(Style::default().bg(NIGHT)), area);
    if app.screen == Screen::Welcome {
        welcome_screen(f, app);
        return;
    }
    let ok = app.outcome == Some(Ok(()));
    let failed = app.screen == Screen::Done && matches!(app.outcome, Some(Err(_)));
    let finished = app.screen == Screen::Done && ok;
    let cw = card_w(app)
        .min(area.width.saturating_sub(2))
        .max(area.width.min(20));
    let inner_w = cw.saturating_sub(8);
    let room = usize::from(inner_w);
    let list_h = usize::from(area.height.saturating_sub(28)).clamp(3, 10);
    // *Done*'s card is laid out for all its words from the first frame, and
    // under the bird of every other step, so the bird lands where it was:
    // the rows (borders included) the card has under it.
    let usual = Simurgh::fitting(BIRD_CAP.min(area.width), area.height.saturating_sub(2) / 3)
        .map_or(0, Simurgh::height);
    let card_room = area.height.saturating_sub(2 + 3 + 2 + usual);
    let lines = screen_lines(app, room, list_h, card_room, failed, area.height);
    let need = rows_of(&lines, inner_w).saturating_add(4);
    let show_log = (app.screen == Screen::Installing && app.details)
        || (failed && !app.log.is_empty() && !app.hide_log);
    let at = places(app, area, need, show_log, BIRD_CAP);
    let home = at.bird.map(|(bird, x, y)| bird.at(x - area.x, y - area.y));
    // The three wing beats after a finished install, where there is a bird
    // (it never leaves its place); with none the words are there at once.
    let flaps = finished && home.is_some();
    let flapping = flaps && !app.anim_over();
    let settle = if flaps {
        app.anim.saturating_sub(app.anim_len())
    } else {
        1 << 20
    };
    // As the install is done, its card opens out into *Done*'s.
    let card_at = if finished && app.anim < CARD_GROW {
        opening(app, area, at.card)
    } else {
        at.card
    };
    // The keys a line under the card, where the eye already is.
    let end = at.log.unwrap_or(card_at);
    let bottom = area.y + area.height.saturating_sub(1);
    let foot = Rect {
        y: (end.y + end.height + 1).min(bottom),
        height: 1.min(area.height),
        ..area
    };
    f.render_widget(Paragraph::new(footer(app, area.width)), foot);
    if let Some(t) = at.thread {
        f.render_widget(Paragraph::new(thread(app, t.width)), t);
    }
    let lines = if finished {
        reveal(lines, settle)
    } else {
        let frame = app.fade.min(FADE_FRAMES);
        typed(faded(lines, frame), app.since)
    };
    let block = card(title(app));
    f.render_widget(
        Paragraph::new(lines)
            .block(block)
            .wrap(Wrap { trim: false }),
        card_at,
    );
    if let Some(log) = at.log {
        f.render_widget(
            Paragraph::new(log_lines(app, log)).block(card("Details")),
            log,
        );
    }
    // The bird, over everything else.
    let mut c = Canvas::new(area);
    if let Some(p) = home {
        let (lit, breath) = gathered(app);
        match app.screen {
            Screen::Done if flapping => simurgh::flap(&mut c, p, app.anim, app.tick),
            Screen::Done if ok && settle < simurgh::GLOW_FRAMES => {
                simurgh::glow(&mut c, p, settle, app.tick);
            }
            Screen::Done if ok => simurgh::mark(&mut c, p, app.tick, LIGHT),
            Screen::Done if failed => simurgh::land(&mut c, p, lit, app.anim, app.tick),
            _ => simurgh::gather(
                &mut c,
                p,
                &Gather {
                    lit,
                    from: gathered_on(app.came_from).min(lit),
                    since: app.since,
                    breath,
                    tick: app.tick,
                },
            ),
        }
    }
    c.paint(f.buffer_mut(), app.rgb);
    if let (Screen::Summary, Some(focus), Some(p)) = (app.screen, app.sure, &app.plan) {
        are_you_sure(f, app, p, at.card, focus);
    }
    if app.rgb {
        canvas::to_rgb(f.buffer_mut());
    }
}
