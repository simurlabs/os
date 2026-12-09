//! What each screen draws (ADR 0069). One rounded slate card per screen,
//! the steps at its left (or above it on a small console), the key caps at
//! the bottom. Words only: what the install does in detail is in its log.

use super::disk_map;
use super::simurgh::Simurgh;
use super::theme::{
    AMBER, CLAY, DUSK, FIRUZE, HAIRLINE, IVORY, LIFT, LINEN, NIGHT, PARCHMENT, SAFFRON, SAGE,
    SLATE, VEIL, fg,
};
use super::{
    ANIM_FRAMES, App, FADE_FRAMES, HowStep, INSTALL_LOG, Picker, RAction, RESCUE_MENU, RStage,
    Screen, WAction, YOU, fit, fmt_left, fmt_secs, printable, qr_rows,
};
use ratatui::layout::{Constraint, Layout, Rect};
use ratatui::style::Style;
use ratatui::text::{Line, Span};
use ratatui::widgets::{Block, BorderType, Borders, Clear, Padding, Paragraph, Wrap};
use simurvan_install_core::answers::Install;
use simurvan_install_core::hardware::Level;
use simurvan_install_core::medium::Verdict;
use simurvan_install_core::plan::Plan;
use simurvan_install_core::regions::Zone;
use simurvan_install_core::rescue;

/// The steps of the guided install, as the rail names them.
pub const STEPPER: [&str; 9] = [
    "Welcome",
    "Keyboard",
    "Computer",
    "Disk",
    "How",
    "You",
    "Time zone",
    "Summary",
    "Installing",
];

/// Where the stepper is: the index of the current screen in [`STEPPER`].
pub fn stepper_at(screen: Screen) -> usize {
    match screen {
        Screen::Welcome | Screen::Rescue | Screen::Wifi => 0,
        Screen::Keyboard => 1,
        Screen::Machine => 2,
        Screen::Disk => 3,
        Screen::How => 4,
        Screen::You => 5,
        Screen::Region => 6,
        Screen::Summary => 7,
        Screen::Installing | Screen::Done => 8,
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

/// Columns the rail of steps takes at the card's left, its gap included.
const RAIL_W: u16 = 22;
/// Rows a screen needs for the rail: every step with a line between.
const RAIL_MIN_H: u16 = 24;
/// The card's width (the rail beside it on a wide console).
const CARD_W: u16 = 96;

fn hint(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), fg(DUSK))
}

fn text(s: &str) -> Line<'static> {
    Line::styled(s.to_owned(), fg(IVORY))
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

/// A typed field: label, value (dots for secrets), a blinking cursor.
fn field(app: &App, label: &str, value: &str, secret: bool, sel: bool) -> Line<'static> {
    let v = if secret {
        "\u{2022}".repeat(value.chars().count())
    } else {
        value.to_owned()
    };
    let cursor = if sel && (app.tick / 8).is_multiple_of(2) {
        "\u{2581}"
    } else {
        " "
    };
    Line::from(vec![
        Span::styled(
            format!("  {label:<16}"),
            if sel { fg(SAFFRON) } else { fg(PARCHMENT) },
        ),
        Span::styled(
            format!(" {v}{cursor} "),
            if sel {
                Style::default().fg(LINEN).bg(LIFT)
            } else {
                fg(IVORY)
            },
        ),
    ])
}

/// A searchable list: the query line, then a window of rows around the
/// selection.
fn picker_lines(
    app: &App,
    p: &Picker,
    rows: &dyn Fn(usize) -> String,
    height: usize,
) -> Vec<Line<'static>> {
    let mut lines = vec![field(app, "Search", &p.query, false, true), blank()];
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
    lines.push(hint(&format!("   {} of {}", p.sel + 1, p.shown.len())));
    lines
}

/// The steps as a rail beside the card: each step on its own row, a line
/// joining them that fills as they are done, the current one lit, and
/// where it stands under them.
pub fn rail(app: &App, room: u16) -> Vec<Line<'static>> {
    let at = stepper_at(app.screen);
    let finished = app.screen == Screen::Done && app.outcome == Some(Ok(()));
    let joins = usize::from(room) >= STEPPER.len() * 2 + 2;
    let mut out: Vec<Line<'static>> = Vec::new();
    for (i, n) in STEPPER.iter().enumerate() {
        if i > 0 && joins {
            let col = if i <= at || finished {
                SAFFRON
            } else {
                HAIRLINE
            };
            out.push(Line::styled("  \u{2502}", fg(col)));
        }
        let done = i < at || finished;
        out.push(if done {
            Line::from(vec![
                Span::styled("  \u{2713}  ", fg(SAGE)),
                Span::styled((*n).to_owned(), fg(PARCHMENT)),
            ])
        } else if i == at {
            Line::from(vec![
                Span::styled("  \u{25CF}  ", fg(SAFFRON)),
                Span::styled(format!("{n} "), fg(LINEN)),
            ])
        } else {
            Line::from(vec![
                Span::styled("  \u{25CB}  ", fg(HAIRLINE)),
                Span::styled((*n).to_owned(), fg(DUSK)),
            ])
        });
    }
    out.push(blank());
    let where_ = if finished {
        "all done".to_owned()
    } else {
        format!("step {} of {}", at + 1, STEPPER.len())
    };
    out.push(hint(&format!("  {where_}")));
    out
}

/// The steps in one line above the card, on a small console: each step
/// done with a check, the current one lit, the rest dim. Where even that
/// is too wide, only the marks and the current step's name.
pub fn stepper(app: &App, room: u16) -> Line<'static> {
    let at = stepper_at(app.screen);
    let finished = app.screen == Screen::Done && app.outcome == Some(Ok(()));
    let full: usize =
        STEPPER.iter().map(|n| n.chars().count() + 2).sum::<usize>() + 3 * (STEPPER.len() - 1) + 2;
    let names = full <= usize::from(room);
    let mut spans: Vec<Span<'static>> = Vec::new();
    for (i, n) in STEPPER.iter().enumerate() {
        if i > 0 {
            let col = if i <= at { SAFFRON } else { HAIRLINE };
            let join = if names { " \u{2500} " } else { "\u{2500}" };
            spans.push(Span::styled(join, fg(col)));
        }
        let done = i < at || finished;
        let (mark, st) = if done {
            ("\u{2713}", fg(SAGE))
        } else if i == at {
            ("\u{25CF}", Style::default().fg(NIGHT).bg(SAFFRON))
        } else {
            ("\u{25CB}", fg(DUSK))
        };
        let lit = i == at && !done;
        let label = match (names || lit, lit) {
            (true, true) => format!(" {mark} {n} "),
            (true, false) => format!("{mark} {n}"),
            (false, _) => mark.to_owned(),
        };
        spans.push(Span::styled(label, st));
    }
    let width: usize = spans.iter().map(Span::width).sum();
    let pad = usize::from(room).saturating_sub(width) / 2;
    spans.insert(0, Span::raw(" ".repeat(pad)));
    Line::from(spans)
}

/// The card every screen is drawn in.
fn card(title: &str) -> Block<'static> {
    Block::default()
        .borders(Borders::ALL)
        .border_type(BorderType::Rounded)
        .border_style(fg(HAIRLINE).bg(NIGHT))
        .title(Span::styled(format!(" {title} "), fg(LINEN)))
        .padding(Padding::new(3, 3, 1, 1))
        .style(Style::default().bg(SLATE).fg(IVORY))
}

/// A button: saffron when focused (clay when it erases), a lifted cap
/// otherwise.
fn button(label: &str, focused: bool, erases: bool) -> Span<'static> {
    let st = match (focused, erases) {
        (true, true) => Style::default().fg(NIGHT).bg(CLAY),
        (true, false) => Style::default().fg(NIGHT).bg(SAFFRON),
        (false, _) => Style::default().fg(IVORY).bg(LIFT),
    };
    Span::styled(format!("  {label}  "), st)
}

fn buttons(left: &str, right: &str, focus: usize, erases: bool) -> Line<'static> {
    Line::from(vec![
        Span::raw("  "),
        button(left, focus == 0, false),
        Span::raw("   "),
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

/// How the stick's self-check stands, in one quiet line.
fn medium_line(v: &Verdict, tick: usize) -> Line<'static> {
    let spin = ["\u{25D0}", "\u{25D3}", "\u{25D1}", "\u{25D2}"][(tick / 4) % 4];
    let (mark, col, words) = match v {
        Verdict::Good { .. } => ("\u{2713}", SAGE, "The USB stick is intact".to_owned()),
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

fn welcome(app: &App, lines: &mut Vec<Line<'static>>) {
    lines.push(Line::styled("Welcome to Simurvan", fg(LINEN)));
    lines.push(text(
        "Let's put Simurvan on this computer. Nothing changes on any disk until you say so on the last screen.",
    ));
    lines.push(blank());
    let missing: Vec<_> = app.checks.iter().filter(|c| !c.ok).collect();
    if missing.is_empty() {
        lines.push(Line::from(vec![
            Span::styled("  \u{2713}  ", fg(SAGE)),
            Span::styled("This computer is ready", fg(IVORY)),
        ]));
    }
    for c in missing {
        lines.push(Line::from(vec![
            Span::styled("  \u{2715}  ", fg(AMBER)),
            Span::styled(format!("{}: ", c.name), fg(IVORY)),
            Span::styled(printable(&c.detail), fg(PARCHMENT)),
        ]));
    }
    lines.push(medium_line(&app.medium, app.tick));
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

fn machine(app: &App, lines: &mut Vec<Line<'static>>, room: usize) {
    let stops = app.hardware.items.iter().any(|i| i.level == Level::Stop);
    lines.push(text(if stops {
        "Something here needs to change before Simurvan can go on this computer:"
    } else {
        "This computer, as Simurvan will use it. Everything here works with Simurvan."
    }));
    lines.push(blank());
    let rows: Vec<(String, String)> = app
        .hardware
        .items
        .iter()
        .map(|i| part(app, &i.what, &i.found))
        .collect();
    let col_w = rows
        .iter()
        .map(|(name, _)| name.chars().count() + 2)
        .max()
        .unwrap_or(12);
    // Mark (5 columns) and name, then the finding and its advice in one
    // column of their own, so a wrapped line reads on under its text.
    let indent = col_w + 5;
    let width = room.saturating_sub(indent);
    for (i, (name, found)) in app.hardware.items.iter().zip(rows) {
        let (mark, col) = match i.level {
            Level::Ok => ("\u{2713}", SAGE),
            Level::Note => ("\u{2022}", AMBER),
            Level::Stop => ("\u{2715}", CLAY),
        };
        for (n, piece) in pieces(&found, width).into_iter().enumerate() {
            let head = if n == 0 {
                vec![
                    Span::styled(format!("  {mark}  "), fg(col)),
                    Span::styled(format!("{name:<col_w$}"), fg(IVORY)),
                ]
            } else {
                vec![Span::raw(" ".repeat(indent))]
            };
            let mut spans = head;
            spans.push(Span::styled(piece, fg(PARCHMENT)));
            lines.push(Line::from(spans));
        }
        if !i.todo.is_empty() {
            let advice = if i.level == Level::Stop { CLAY } else { DUSK };
            for piece in pieces(&printable(&i.todo), width) {
                lines.push(Line::from(vec![
                    Span::raw(" ".repeat(indent)),
                    Span::styled(piece, fg(advice)),
                ]));
            }
        }
    }
    if app.hardware.items.is_empty() {
        lines.push(Line::styled("The hardware could not be read.", fg(AMBER)));
    }
}

fn choose_disk(app: &App, lines: &mut Vec<Line<'static>>, room: usize) {
    lines.push(text("Where should Simurvan go? Choose a disk:"));
    lines.push(blank());
    let map_w = room.saturating_sub(6).min(72);
    for (i, d) in app.disks.iter().enumerate() {
        let sel = i == app.disk;
        let usable = d.installable();
        let title = disk_map::title(d);
        let tag = disk_map::tag(d).to_owned();
        let gap = room.saturating_sub(title.chars().count() + tag.chars().count() + 4);
        let mut head = choice(&title, sel, usable);
        head.spans.push(Span::styled(
            format!("{}{tag}", " ".repeat(gap)),
            if sel { fg(DUSK).bg(VEIL) } else { fg(DUSK) },
        ));
        lines.push(head);
        if let Some(r) = &d.refused {
            lines.push(Line::styled(format!("   {}", printable(r)), fg(DUSK)));
            lines.push(blank());
            continue;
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
        lines.push(blank());
    }
    if app.disks.is_empty() {
        lines.push(Line::styled(
            "No disk was found on this computer.",
            fg(AMBER),
        ));
    }
}

fn how(app: &App, lines: &mut Vec<Line<'static>>) {
    let Some(d) = app.disks.get(app.disk) else {
        return;
    };
    let name = disk_map::name(d);
    lines.push(Line::styled(
        format!("How should Simurvan go onto {name}?"),
        fg(if app.how == HowStep::Way {
            IVORY
        } else {
            PARCHMENT
        }),
    ));
    lines.push(blank());
    for (i, w) in app.ways.iter().enumerate() {
        let t = match w {
            Install::Free => format!(
                "Next to what is there, in the free space ({}); every other partition is kept",
                d.free_space()
                    .map(|g| disk_map::size(g.bytes()))
                    .unwrap_or_default()
            ),
            Install::Disk => "Erase the whole disk and use all of it".to_owned(),
        };
        lines.push(choice(&t, i == app.way && app.how == HowStep::Way, true));
    }
    if app.ways.len() == 1
        && let Err(why) = d.free_space()
    {
        lines.push(hint(&format!("   Not next to what is there: {why}")));
    }
    if app.how != HowStep::Way {
        lines.push(blank());
        lines.push(Line::styled(
            "Encrypt Simurvan?",
            fg(if app.how == HowStep::Encrypt {
                IVORY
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
        lines.push(field(
            app,
            "Passphrase",
            &app.pass[0],
            true,
            app.pass_field == 0,
        ));
        lines.push(field(app, "Again", &app.pass[1], true, app.pass_field == 1));
        lines.push(hint(
            "   At least 8 characters. You type it at every start, on this keyboard.",
        ));
    }
}

fn you(app: &App, lines: &mut Vec<Line<'static>>) {
    lines.push(text("About you, and a name for this computer."));
    lines.push(blank());
    for (i, name) in YOU.iter().enumerate() {
        lines.push(field(
            app,
            name,
            &app.you[i],
            i == 2 || i == 3,
            i == app.you_field,
        ));
    }
    lines.push(blank());
    lines.push(hint(
        "Your name is shown on the login screen. Your user looks after this computer (sudo).",
    ));
}

/// One row of the summary: what, then what was chosen.
fn fact(what: &str, value: String) -> Line<'static> {
    Line::from(vec![
        Span::styled(format!("  {what:<14}"), fg(PARCHMENT)),
        Span::styled(value, fg(LINEN)),
    ])
}

/// `text` with its first letter a capital.
fn capital(text: &str) -> String {
    let mut c = text.chars();
    c.next()
        .map(|f| f.to_uppercase().chain(c).collect())
        .unwrap_or_default()
}

fn summary(app: &App, p: &Plan, lines: &mut Vec<Line<'static>>, room: usize) {
    let a = &p.answers;
    let disk = disk_map::title(&p.disk);
    lines.push(text(
        "Here is everything you chose. Look it over once more.",
    ));
    lines.push(blank());
    lines.push(fact("Disk", disk.clone()));
    lines.push(fact(
        "Install",
        if p.erases() {
            "on the whole disk, erased first".to_owned()
        } else {
            "next to what is there, in the free space".to_owned()
        },
    ));
    lines.push(fact(
        "Encryption",
        if a.encrypt {
            "on, with a recovery key shown at the end".to_owned()
        } else {
            "off".to_owned()
        },
    ));
    if !a.fullname.is_empty() {
        lines.push(fact("Your name", a.fullname.clone()));
    }
    lines.push(fact(
        "User",
        format!("{} (looks after this computer)", a.username),
    ));
    lines.push(fact("Computer", a.hostname.clone()));
    let zone = app
        .zones
        .iter()
        .find(|z| z.zone == a.timezone)
        .map_or_else(|| a.timezone.clone(), Zone::label);
    lines.push(fact("Time zone", zone));
    lines.push(fact("Keyboard", a.keymap.clone()));
    lines.push(blank());
    lines.extend(disk_map::before_after(p, room.saturating_sub(12).min(70)));
    lines.push(blank());
    if p.erases() {
        lines.push(Line::styled(
            format!("Everything on {disk} will be erased."),
            fg(CLAY),
        ));
    } else {
        lines.push(Line::styled(
            format!("Nothing else on {} is changed.", disk_map::name(&p.disk)),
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
    for w in p.warnings_naming(|_| "Its Windows partition".to_owned()) {
        lines.push(Line::styled(printable(&w), fg(AMBER)));
    }
    lines.push(blank());
    if app.pending.is_some() {
        lines.push(Line::styled(
            "Confirmed. The install begins as soon as the USB stick's check is done.",
            fg(SAFFRON),
        ));
        lines.push(medium_line(&app.medium, app.tick));
        lines.push(hint("Any key but Enter takes it back."));
        return;
    }
    if !app.medium.allows_install() {
        lines.push(medium_line(&app.medium, app.tick));
        lines.push(blank());
    }
    lines.push(buttons(
        "\u{2039} Change something",
        "Install Simurvan",
        app.focus,
        false,
    ));
}

/// The question over the summary, before anything is written.
fn are_you_sure(frame: &mut ratatui::Frame, app: &App, plan: &Plan, over: Rect, focus: usize) {
    let disk = disk_map::title(&plan.disk);
    let mut lines = if plan.erases() {
        vec![
            Line::styled(format!("Erase {disk} and install Simurvan?"), fg(LINEN)),
            text("Everything on it is lost. This cannot be undone."),
        ]
    } else {
        vec![
            Line::styled(
                format!("Install Simurvan in the free space on {disk}?"),
                fg(LINEN),
            ),
            text("Every other partition stays as it is."),
        ]
    };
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
            fg(if failed { CLAY } else { SAFFRON }),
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
            ("\u{2715}", fg(CLAY), fg(CLAY))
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
        lines.push(Line::styled("The install stopped.", fg(CLAY)));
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

/// *Done* after a finished install: the name, the recovery key when there
/// is one, and how to leave.
fn done(app: &App, lines: &mut Vec<Line<'static>>, height: u16) {
    if !app.anim_over() {
        return;
    }
    lines.push(Line::styled("Simurvan is installed.", fg(LINEN)));
    lines.push(blank());
    if let Some(k) = &app.recovery {
        lines.push(Line::styled(
            "Your recovery key: write it down now, it is shown only here.",
            fg(AMBER),
        ));
        lines.push(Line::styled(k.clone(), fg(SAFFRON)));
        lines.push(text(
            "Forgot the passphrase? Type this at its prompt, dashes included.",
        ));
        lines.push(blank());
        let qr = qr_rows(k);
        if !qr.is_empty() && usize::from(height) >= lines.len() + qr.len() + 8 {
            for r in qr {
                lines.push(Line::styled(r, fg(IVORY)));
            }
            lines.push(blank());
        }
        let typed = format!(
            "{}{}",
            app.key_back,
            "_".repeat(6usize.saturating_sub(app.key_back.len()))
        );
        lines.push(Line::styled(
            format!("Its last 6 digits, typed back: {typed}"),
            fg(AMBER),
        ));
        lines.push(blank());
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
        lines.push(field(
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
            lines.push(field(app, "Passphrase", &r.secret, true, true));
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
fn keys(app: &App) -> Vec<(&'static str, &'static str)> {
    let ok = app.outcome == Some(Ok(()));
    match app.screen {
        Screen::Welcome => vec![
            ("Enter", "begin"),
            ("W", "Wi-Fi"),
            ("R", "repair an installed Simurvan"),
            ("Esc", "leave"),
        ],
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
        Screen::Machine => vec![("Enter", "continue"), ("Esc", "back")],
        Screen::Disk => vec![
            ("\u{2191}\u{2193}", "choose"),
            ("Enter", "this disk"),
            ("Esc", "back"),
        ],
        Screen::How if app.how == HowStep::Passphrase => vec![
            ("\u{2191}\u{2193}", "move"),
            ("Enter", "next"),
            ("Esc", "back"),
        ],
        Screen::You => vec![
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
            ("\u{2190}\u{2192}", "move"),
            ("Enter", "choose"),
            ("Esc", "back"),
        ],
        Screen::Installing if app.details => vec![("Enter", "hide the details")],
        Screen::Installing => vec![("Enter", "show the details")],
        Screen::Done if !app.anim_over() && ok => vec![("any key", "skips")],
        Screen::Done if app.recovery.is_some() && ok => {
            vec![("0-9", "the key's last 6 digits"), ("Enter", "go on")]
        }
        Screen::Done if app.reboot && ok => vec![("Enter", "restart")],
        Screen::Done if matches!(app.outcome, Some(Err(_))) && app.ran.is_some() => {
            vec![("R", "run it again"), ("Enter", "leave")]
        }
        Screen::Done => vec![("Enter", "finish")],
    }
}

/// The key caps along the bottom.
fn footer(app: &App) -> Line<'static> {
    let mut spans = vec![Span::raw("  ")];
    for (i, (k, what)) in keys(app).into_iter().enumerate() {
        if i > 0 {
            spans.push(Span::raw("    "));
        }
        spans.push(Span::styled(
            format!(" {k} "),
            Style::default().fg(LINEN).bg(LIFT),
        ));
        spans.push(Span::styled(format!(" {what}"), fg(DUSK)));
    }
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
        Screen::Machine => "This computer",
        Screen::Disk => "Disk",
        Screen::How => "How",
        Screen::You => "You",
        Screen::Region => "Time zone",
        Screen::Summary => "Summary",
        Screen::Installing => "Installing Simurvan",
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
) -> Vec<Line<'static>> {
    let mut lines: Vec<Line<'static>> = Vec::new();
    match app.screen {
        Screen::Welcome => welcome(app, &mut lines),
        Screen::Keyboard => {
            lines.push(text(
                "Which keyboard? Type to search. It works as soon as you choose it,",
            ));
            lines.push(text(
                "so the passphrase and password are typed as they will be at every start.",
            ));
            lines.push(blank());
            lines.extend(picker_lines(
                app,
                &app.map,
                &|i| app.maps.get(i).cloned().unwrap_or_default(),
                list_h,
            ));
        }
        Screen::Machine => machine(app, &mut lines, room),
        Screen::Disk => choose_disk(app, &mut lines, room),
        Screen::How => how(app, &mut lines),
        Screen::You => you(app, &mut lines),
        Screen::Region => {
            lines.push(text(
                "Where are you? Type a country or a city: the clock follows it.",
            ));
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
                summary(app, p, &mut lines, room);
            }
        }
        Screen::Installing => installing(app, &mut lines, room),
        Screen::Done if failed => installing(app, &mut lines, room),
        Screen::Done => done(app, &mut lines, height),
        Screen::Rescue => repair(app, &mut lines, list_h),
        Screen::Wifi => wifi(app, &mut lines, list_h),
    }
    if let Some(e) = app.error.as_ref().filter(|_| app.sure.is_none()) {
        lines.push(blank());
        lines.push(Line::styled(
            printable(e),
            fg(if failed { CLAY } else { AMBER }),
        ));
    }
    lines
}

/// The Simurgh above the card on *Welcome*, *Installing* and *Done*, when
/// it fits beside the `need` rows the card takes. Returns where the card
/// goes below it, or `None` when no bird fits.
fn simurgh_above(f: &mut ratatui::Frame, app: &App, inner: Rect, need: u16) -> Option<Rect> {
    let spare = inner.height.saturating_sub(need).saturating_sub(1);
    let bird = if app.screen == Screen::Installing {
        Simurgh::fitting(inner.width.min(36), spare.min(18))
    } else {
        Simurgh::fitting(inner.width, spare)
    }?;
    let [top, _, rest] = Layout::vertical([
        Constraint::Length(bird.height()),
        Constraint::Length(1),
        Constraint::Min(3),
    ])
    .areas(inner);
    let shown = if app.screen == Screen::Done && !app.anim_over() {
        app.anim * usize::from(bird.width()) * 3 / (ANIM_FRAMES * 2)
    } else {
        usize::MAX
    };
    f.render_widget(Paragraph::new(bird.lines(top.width, app.tick, shown)), top);
    Some(rest)
}

/// Draw the current screen.
pub fn draw(f: &mut ratatui::Frame, app: &App) {
    let area = f.area();
    f.render_widget(Block::default().style(Style::default().bg(NIGHT)), area);
    let [_, body, _, foot] = Layout::vertical([
        Constraint::Length(1),
        Constraint::Min(5),
        Constraint::Length(1),
        Constraint::Length(1),
    ])
    .areas(area);
    f.render_widget(
        Paragraph::new(footer(app)).style(Style::default().bg(NIGHT)),
        foot,
    );
    let steps_shown = !matches!(app.screen, Screen::Rescue | Screen::Wifi);
    let outer = centre(body, CARD_W + RAIL_W);
    let rail_on = steps_shown && outer.width >= CARD_W + RAIL_W && body.height >= RAIL_MIN_H;
    let mut inner = if rail_on {
        Rect {
            x: outer.x + RAIL_W,
            width: outer.width - RAIL_W,
            ..outer
        }
    } else {
        centre(body, CARD_W)
    };
    if steps_shown && !rail_on {
        let [line, _, rest] = Layout::vertical([
            Constraint::Length(1),
            Constraint::Length(1),
            Constraint::Min(3),
        ])
        .areas(inner);
        f.render_widget(Paragraph::new(stepper(app, line.width)), line);
        inner = rest;
    }
    let room = usize::from(inner.width.saturating_sub(8));
    let list_h = usize::from(inner.height.saturating_sub(12)).clamp(3, 14);
    let failed = app.screen == Screen::Done && matches!(app.outcome, Some(Err(_)));
    let lines = screen_lines(app, room, list_h, inner.height, failed);
    // The Simurgh above the card where it belongs and has the room.
    let need = rows_of(&lines, inner.width.saturating_sub(8)).saturating_add(4);
    let hero = matches!(app.screen, Screen::Welcome | Screen::Installing)
        || (app.screen == Screen::Done && !failed);
    let show_log =
        (app.screen == Screen::Installing && app.details) || (failed && !app.log.is_empty());
    let mut card_area = if hero && !show_log {
        simurgh_above(f, app, inner, need).unwrap_or(inner)
    } else {
        inner
    };
    // A card ends below what it says; the screen around it stays night.
    if !show_log {
        card_area.height = card_area.height.min(need);
    }
    if rail_on {
        let r = Rect {
            x: outer.x,
            y: card_area.y,
            width: RAIL_W - 2,
            height: inner.height.saturating_sub(card_area.y - inner.y),
        };
        f.render_widget(Paragraph::new(rail(app, r.height)), r);
    }
    let lines = faded(lines, app.fade.min(FADE_FRAMES));
    if show_log {
        let top_h = need.min(card_area.height.saturating_sub(6));
        let [top, log] =
            Layout::vertical([Constraint::Length(top_h), Constraint::Min(5)]).areas(card_area);
        f.render_widget(
            Paragraph::new(lines)
                .block(card(title(app)))
                .wrap(Wrap { trim: false }),
            top,
        );
        f.render_widget(
            Paragraph::new(log_lines(app, log)).block(card("Details")),
            log,
        );
    } else {
        f.render_widget(
            Paragraph::new(lines)
                .block(card(title(app)))
                .wrap(Wrap { trim: false }),
            card_area,
        );
    }
    if let (Screen::Summary, Some(focus), Some(p)) = (app.screen, app.sure, &app.plan) {
        are_you_sure(f, app, p, card_area, focus);
    }
}
