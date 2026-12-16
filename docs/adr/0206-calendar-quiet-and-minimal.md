# ADR 0206: Calendar, quiet and minimal

- Status: proposed (2026-12-16)
- Builds on: ADR 0138 (Solar Hijri date), ADR 0187 (Calendar panel), ADR 0200 (how panels answer a person)

## Context

The Calendar panel (ADR 0187) drew every day as a bordered cell with the
Solar Hijri day in its corner, a filled box for today's words, and the days
of the months around it. It worked but read as busy, and Saman asked for a
calendar that is much more beautiful and minimal. Left and Right turned the
month, so no day could be chosen.

## Decision

1. Today first: the day's number large and light, its weekday and month
   beside it, the time quietly on the right. With the Solar Hijri date on
   (bar `date: jalali`) it is one quiet line under them.
2. The month as bare numbers: no borders, no rounded corners, other months'
   days faint, always six weeks, every day a square cell, the panel large. Today is a square of
   accent; the chosen day is a quiet fill (ADR 0200). Fridays are red only
   where the Persian date is on; its day number sits small under each day.
3. Arrows move the chosen day (Left and Right a day, Up and Down a week);
   crossing the month's edge turns it. Page Up and Page Down turn a month,
   keeping the day or the month's last day. T (or Home) comes back to today.
   A click chooses a day; two quiet chevrons turn the month.
4. One line under the month says the chosen day in words and how far it is
   (Today, Tomorrow, In 3 days, 2 weeks ago, In 3 months).
5. The month slides 14 px from the way it turned and fades in; nothing moves
   with reduced motion. Keys at the foot name T only away from today.

6. Square (Saman, 2026-12-16): the panel is as tall as it is wide (600 by
   600; the page is the width less the card's 32 px of margin). To fit, the
   first line is the chosen day rather than today: its number large, its
   weekday and month, how far it is from today and the time on the right,
   with the month's chevrons above them. The month takes the height left;
   each day is a square tile inside its cell.

## Consequences

- The panel has no events yet; a day can be chosen, so events can be added
  later without changing how it is used.
- Not verified on real hardware.

## Tests

`tests/shell_calendar_test.sh` (19 checks, in CI; square tiles and the square panel added after Saman asked for a large, square calendar).
