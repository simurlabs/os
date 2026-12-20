# ADR 0249: The menu's and panels' edge like the windows'

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Extends: ADR 0248 (the shell's surface wears a hairline), ADR 0195 (Appearance), ADR 0202 (panels framed like windows)

## Context

ADR 0248 edged the menu, every panel and the tray's menu with the theme's
1 px hairline. On 2026-12-20 Saman asked for a setting that makes that
edge look like the windows' border instead. The windows' border is the
accent at the window border's width (Appearance's "Window border", 1 to 3
px, 2 by default) on the focused window.

## Decision

1. Appearance's choice gains `edge`: `hairline` (the default) or `window`.
   `simurvan appearance set --edge hairline|window` keeps it in
   `appearance.json`; a file written before reads as `hairline`, and
   anything else is refused.
2. The shell reads it from the file like the text size
   (`Appearance.edgeLikeWindows`). `Surface` draws its edge, still over its
   content and square, as the accent at `Theme.windowBorder` when it is
   `window`, else the theme's border colour at `border_width`.
3. The Appearance page shows "Menu and panel edge" with two choices,
   Hairline and Like windows, under the windows' border and gaps; the
   change shows at once, the page itself sitting in the menu's card.
4. The page's live picture gains a panel beside the two windows, edged as
   chosen, and the picture stays pinned at the top of the card while the
   page scrolls (Saman asked to see the choice live there). `ScrollList`
   gains `topInset`, so a row reached by the keyboard is revealed below the
   pinned picture, never behind it. Before this the picture scrolled out of
   view as soon as the page opened.

## Consequences

- With Like windows, the menu and panels change with the window border's
  width and the accent, as the windows do.
- No new theme key; no animation; one rectangle per open surface, as before.
- The on-screen levels and the notifications keep no line (ADR 0247).
- Not checked: a GPU, a real screen, a real session or real hardware.

## Tests

- `appearance_panel`: `the_edge_is_a_hairline_until_chosen_and_an_old_file_still_reads`;
  `check_refuses_what_the_page_never_offers` refuses an unknown edge.
- `tests/shell_hci_test.sh`: the surface's edge follows the choice; the
  page offers both; the flag is sent; the live picture shows a panel edged
  as chosen and stays pinned; a focused row is revealed below it.
- `tests/menu_perf_test.sh`: the card stays square and edged either way.
