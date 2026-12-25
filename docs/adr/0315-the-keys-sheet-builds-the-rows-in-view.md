# ADR 0315: The Keys sheet builds the rows in view

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0187 (the Keys panel), ADR 0229 (made to be learnt), ADR 0274 (a sheet keeps its size), ADR 0313 (every panel within the open budget)
- Changes files: `shell/services/KeysLogic.js` (`place`, `near`), `shell/components/NearColumns.qml` (new), `shell/panels/pages/KeysPage.qml`; tests `tests/shell_keys_test.sh`, `tests/keys_sheet_scroll_test.sh`

## Context

ADR 0313's first run on main timed every panel in CI's headless
compositor. Fifteen panels opened in 38 to 49 ms at the median; the Keys
panel took 81 ms (p95 84), closest to the 100 ms budget.

Measured here by taking parts out of a copy of the page, each against the
Wi-Fi panel in the same run (software rendering; this machine is slower
and noisier than CI, so only the differences count):

| Page | Keys p50 | Wi-Fi p50 |
|---|---|---|
| as it was | 173, 134 ms | 73, 72 ms |
| without the list of keys | 82, 81 ms | 73, 71 ms |
| without the SUPER glyph in keycaps | 132, 115 ms | 73, 75 ms |
| without the keys used most | 123, 123 ms | 70, 80 ms |

The list was the cost: on open, All built a row for every key, about 50
rows and their titles, each with its keycaps, though the sheet shows
about eleven a column and scrolls for the rest.

## Decision

1. **Every entry's place is known before it is built.** `KeysLogic.layout`
   gives each entry its height (a row 34 px, a title 28, as the page draws
   them) and its top in its column (2 px between), in `place`.
2. **An entry is built once it comes within 120 px of the view, and kept.**
   Each entry is a Loader of that height; `KeysLogic.near` tells it
   whether it is within 120 px of the part in view (the reach the Install
   page's list keeps); once built it stays, so scrolling back builds
   nothing. The columns keep their layout to the pixel: an unbuilt entry
   takes its height.
3. **The list is its own component, `NearColumns`**, so its behaviour is
   tested under Qt apart from the shell's services; the page gives it the
   columns, the chosen key's id and the row and title it draws (each
   reaches its entry as `parent`).
4. **The chosen key is brought into view by its entry, built or not.** The
   selection's "on" lives on the entry, so moving to a key below the view
   scrolls to it and builds it there.

## Tests

`tests/shell_keys_test.sh` (fail first: 5 checks failed on the page as it
was): the places of the first entries (title 28 at 0, rows 34 at 30 and
66) and every top the one before plus its height and 2; `near` within
120 px either side and not beyond; the page's Loader height, its near and
kept build, and the selection brought into view through the entry.
`tests/keys_sheet_scroll_test.sh` (qmltestrunner, offscreen, in CI) runs
the list with the sheet's own places (actions.json and the menu's keys,
through KeysLogic.sheet and layout): an open builds exactly the entries
within 120 px of the view, at most half of them; every entry sits at its
top with its height, built or not; a row built stays the same item after
scrolling to the end and back, and the rows scrolled past stay built; the
chosen key at the end of a column, not built, is scrolled to, built,
shown whole and drawn as chosen, and one above the view is scrolled back
to. Each of four broken versions of the list fails it (every entry
built; built only while near; the chosen key not scrolled to; an entry
as tall as its built row).

The sheet rendered on main and with this change (opened, and with the
selection moved 26 rows down so it scrolls) differs in no pixel but the
clock's.

Measured here with the change, against Wi-Fi in the same run: 114, 117,
107 ms against 77, 73, 73 (as it was: 129, 134, 128 against 72, 74, 75).
CI's own figure comes with this change's run (ADR 0313).

Not checked: a real GPU (where each SUPER glyph is also its own small
multisampled layer, ADR 0267); a screen reader reading keys not yet built.
