# 0150. A neighbour stays beside a rescaled screen

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0028](0028-one-home-for-simurvan-files.md), decision on
  `simurvan monitors apply` ("sets only screens whose scale differs"):
  a screen whose place must change to stay beside a rescaled one gets a
  rule too.
- Audit RC-21 (low), its follow-up: after PR #216 `monitors apply` keeps
  each screen's mode and position, but a position kept while a neighbour's
  scale changes opens a gap or an overlap.

## Context

Hyprland places screens in logical pixels: a 2560 px wide panel at scale
1.25 is 2048 wide, at 1.6 it is 1600. `hyprctl -j monitors` gave a monitor
at `x = 2048`, right of the panel. `monitors apply` scaled the panel to
1.6 and sent the monitor's rule with `position = "2048x0"` unchanged: a
448 px strip with no screen, which the pointer cannot cross and where
Hyprland's layout breaks. Scaling the other way (the panel wider) overlaps
the two.

## Decision

1. `machine::arrange` takes the scales `plan` chose and computes every
   enabled screen's place again. Screens are visited in order of their old
   `x` (then `y`); a screen whose left edge was another's right edge (and
   whose rows overlap it) is placed at that screen's new `x` plus its new
   logical width. The same is done down the `y` axis with bottom edges.
   A row or a column of three follows along, since each screen's
   neighbour is placed before it.
2. A logical size is the mode over the scale, rounded (`STEPS` already
   keep whole pixels).
3. A screen whose scale stays but whose place changes gets a rule too, at
   its own scale. A screen the user rules (`--skip`) or that is disabled is
   never moved; a screen that touched no edge keeps its place.
4. The mode is kept as before (PR #216).

## Consequences

- Two or more screens stay joined after a hot-plug, a login or a reload
  rescales one of them.
- `--dry-run` prints `NAME: scale S at XxY` for every rule it would send.
- A layout with screens deliberately apart is left apart; a layout with
  screens touching only at a corner is not joined (no shared row or column).

## Checked

- `machine::tests::a_neighbour_stays_beside_a_screen_whose_scale_changed`
  and `a_row_of_three_and_a_column_follow_along` fail with the two
  placement lines in `arrange` taken out; `the_users_screen_is_never_moved_and_a_lone_screen_stays`.
- `tests/hypr_lua_check.py` (CI): the desktop's own `monitors apply` on two
  screens sends DP-1 at `1600x0`, and with the user's eDP-1 rule DP-1
  stays at `2048x0`.
