# ADR 0216: Calendar is a large square, and its Solar Hijri days are checked

- Status: proposed (2026-12-17)
- Builds on: ADR 0206 (the Calendar panel), ADR 0187, ADR 0138 (the Solar Hijri date), ADR 0200

## Context

Saman (2026-12-17) asked for the Calendar to be bigger and square, with
the words around the month in step with its size, and asked whether the
days are real, since Solar Hijri months have 29, 30 or 31 days.

## Decision

1. The panel is a square of 820 px, or as much as the screen's height
   leaves above the bar (`Screen.height - 120`), never under 560.
2. Every day of the month is a faint square tile; today stays a square
   of accent and the chosen day a stronger fill. Still no borders.
3. The chosen day's number, its weekday, month, Solar Hijri date, how far
   it is, the time, the month arrows and the weekday letters grow with the
   panel (`k = width / 600`); the day numbers are larger. The title and the
   key hints keep the size every panel uses.
4. Gregorian days come from the system's date arithmetic. The Solar Hijri
   days come from `Clock.toJalali`; the calendar test now runs it against
   fixed days (Nowruz in leap and common years, the end of a 31-day month,
   today) and over 1990 to 2090: months 1 to 6 have 31 days, 7 to 11 have
   30, Esfand 29 or 30. It matched a separate Solar Hijri library on every
   day of that range when written.

## Consequences

- The month reads at a glance on a large screen and still fits a small one.
- A change that breaks the Solar Hijri days fails `tests/shell_calendar_test.sh`.
- The grid still shows Gregorian months with the Solar Hijri day under
  each one; a Solar Hijri month grid is a separate decision.
- Not checked: a small screen, the Persian layout on screen, click and
  keyboard in the preview.
