# ADR 0217: The Simurvan menu, rebuilt: frequent apps, an app grid, sections, lit letters and sums

- Status: proposed (2026-12-17)
- Builds on: ADR 0188 (the Simurvan menu), ADR 0195 (groups), ADR 0196 (keys from actions.json), ADR 0200

## Context

Saman (2026-12-17) called the menu one of the most important parts of the
desktop shell and asked for it to be first-rate. It was a narrow list of
small rows; search mixed scattered-letter hits with real matches (two
letters could give 36 rows), and nothing showed which letters matched.
After the first draft he asked for no description lines, larger names, no
square behind the icons and clearer icons.

## Decision

1. One card, 620 px wide in every view (Appearance keeps 640), so it never
   jumps sideways; a search mark and a large field at the top, "Simurvan"
   quietly on the right. Inside a group, a chip with the way back and the
   group's name replaces the mark.
2. At rest: the six apps used most (the menu's own how-often, how-lately
   weighting) as large icons; Alt+1 to Alt+6 opens one. Then the seven
   groups with their live word and a chevron.
3. Apps opens as a grid of icons, six across. Arrows move in two
   directions; Left from the first column goes back.
4. Search results fall into sections (Apps, Settings, Switches, Tools,
   Session), the best hit's section first, each with its count; moving
   skips the section names. The letters that matched are lit in the
   accent colour. A hit scoring under 45% of the best is left out.
5. A sum (2+3*4, (1.5+2)^2, 15% of 80, Persian digits) is answered on the
   first row by a small parser, never run as code; Enter copies the
   number (`wl-copy`).
6. Names only, no description line: groups 17 px, rows 16 px. Line icons
   stand alone, 22 to 24 px, in the text's colour, with a slightly bolder
   stroke (`Icon.weight`, 1.75 everywhere else). The selected row is a
   fill, never an accent edge.
7. The words, sums, sections, frequent apps and grid moves live in
   `shell/services/MenuText.js`, plain functions the logic test runs.

## Consequences

- The apps you use are one key away, and search shows why each row is there.
- `tests/shell_logic_test.sh` checks the sums, the lit letters, the
  sections, the frequent apps and the grid moves.
- Not checked: real keyboard and mouse (the preview has no pointer and the
  search shots set the words in a copy), `wl-copy` on a real session, a
  system with many apps, HiDPI.
