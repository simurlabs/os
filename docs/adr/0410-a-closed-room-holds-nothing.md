# 0410. A closed room holds no picture

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0404 (the Themes room is one row of cards), ADR 0405 (the wallpaper changer is the same row), ADR 0396 (idle memory in the login bench), ADR 0245 (the menu is made once and only shown)

## Context

The login bench of run 53077823541 read the shell's resident memory at
idle 16 MB higher [+5, +33] and Hyprland's 8 MB higher [+2, +22] on an
ISO with the themes row (#498) and the wallpaper changer (#499) than on
main's ISO from before them (run 53039727158). The next bench, run
53082966869, did not repeat it: the same ISO against a later branch with
both rooms read the shell's median 493 to 476 MB (that side's boots
430-553) and Hyprland's 239 to 232 MB (219-268). So the rise is not
established. Reading the two rooms closed still found two things they
keep alive:

1. **Both rooms kept their pictures after closing.** A card near the
   chosen one decoded its picture at the card's size (about 880x550 at
   1080p, some 1.9 MB each, up to nine cards a room) whether the room was
   on the screen or not, so a room opened once held them for the rest
   of the session. The bench never opens a room, so it does not see
   this; a person does.
2. **The wallpaper changer keeps a full-screen window on every screen at
   rest**, like the Themes room (made once per screen and only shown,
   ADR 0245's reasoning): a transparent layer surface with no input,
   whose buffers the shell and the compositor still hold.

## Decision

1. **A card keeps its picture only while its row is on the screen**
   (`keepsPicture: row.visible && (…)` in `CardRow`), in both rooms.
   Opening decodes the near cards again, asynchronously, so the first
   frame never waits on a picture; the pictures fade in as they did on a
   first opening.
2. **Both rooms stay made once per screen and only shown.** Making the
   changer only while open (a `LazyLoader` per screen, tried on this
   branch at 786f3013) let go of its surface at rest, but its open to
   first frame went to 93 ms (p95 96) in a live speed run where the
   Themes room, the same row made once, took 41 ms (p95 43): most of the
   100 ms budget, for a saving the bench had not shown. The login bench
   of that version, run 53091598516 (main's ISO of run 53077330552
   against it), reads what the surface costs at idle; if it is worth
   having, the way to it is one window shared by both rooms, which costs
   no open time, in a record of its own.

## Consequences

- A room opened and closed gives its pictures back, up to some 17 MB a
  room at 1080p by the arithmetic above; no memory number is claimed for
  it, since no bench opens a room.
- Opening a room decodes its near pictures each time, off the thread
  that draws: the room's first frame is unchanged, and its pictures
  arrive a moment later, as on a first opening.

## Tests

- `tests/theme_switcher_keys_test.sh` (real `PickerStage` and `CardRow`
  under `qmltestrunner`): `test_10_a_closed_room_holds_no_picture`, the
  stage hidden lets every card's picture go (status Null), shown again
  the near cards decode theirs again. On main's `CardRow` the pictures
  stay Ready while hidden.
- `tests/closed_rooms_hold_nothing_test.sh`: the wiring and the record.
- `tests/shell_live_speed_test.sh`: both rooms' open to first frame,
  unchanged by this.
