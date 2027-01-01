# 0410. A closed room holds nothing

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0404 (the Themes room is one row of cards), ADR 0405 (the wallpaper changer is the same row), ADR 0396 (idle memory in the login bench), ADR 0245 (the menu is made once and only shown)
- Amends: ADR 0405 (the changer was made once per screen and only shown)

## Context

The login bench of run 53077823541 read the shell's resident memory at
idle 16 MB higher [+5, +33] and Hyprland's 8 MB higher [+2, +22] on an
ISO with the themes row (#498) and the wallpaper changer (#499) than on
main's ISO from before them (run 53039727158). The next bench, run
53082966869, did not repeat it: the same ISO against a later branch with
both rooms read the shell's median 493 to 476 MB (that side's boots
430-553) and Hyprland's 239 to 232 MB (219-268). So the rise is not
established. Reading
the two rooms closed still found two things they keep alive:

1. **The wallpaper changer kept a full-screen window on every screen at
   rest.** Like the Themes room, it was made once per screen and only
   shown: a transparent layer surface the size of the screen, below
   every window, with no input. Transparent or not, the shell renders
   and commits its buffers and the compositor keeps a copy of what it
   was given. One more such surface per screen is the only part of
   #498/#499 alive at idle before anything opens. What it costs at idle
   is what the bench below measures; nothing is claimed before.
2. **Both rooms kept their pictures after closing.** A card near the
   chosen one decoded its picture at the card's size (about 880x550 at
   1080p, some 1.9 MB each, up to nine cards a room) whether the room was
   on the screen or not, so a room opened once held them for the rest
   of the session. The bench never opens a room, so it does not see
   this; a person does.

## Decision

1. **The wallpaper changer is made when it opens and let go when it
   closes**, on the screen in use only (a `LazyLoader` per screen in
   `shell.qml`, active while `Ui.wallpapersOpen` and that screen is the
   one in use, read by `Ui.onScreen`). At rest it has no surface in the
   shell or in the compositor. It opens as before: made open, it reads
   the lists, opens on the picture in use, and takes the keys.
2. **A picture tried is put back however the changer closes**: `Ui`
   clears `wallpaperTried` whenever `wallpapersOpen` turns off, since the
   window that tried it is gone.
3. **A card keeps its picture only while its row is on the screen**
   (`keepsPicture: row.visible && …` in `CardRow`), in both rooms.
   Opening decodes the near cards again, asynchronously, so the first
   frame never waits on a picture; the pictures fade in as before.
4. **The speed probe says a first frame from a window made already
   open** (`PerfProbe` arms itself on completion too), so the live speed
   check keeps timing the changer, its making now included.
5. The Themes room stays made once per screen and only shown (ADR 0245's
   reasoning for the room opened most), holding no picture while closed.

## Consequences

- The changer's open now includes making its window; the live speed
  check times it against the same budget as every room (ADR 0407), and
  says its p50 and p95 on every run.
- The idle claim rests on the login bench, before (main's ISO) and after
  (this branch's ISO), its `idle_shell_mb` and `idle_hypr_mb` rows; the
  numbers go here when it has run, and nothing is claimed before.

## Tests

- `tests/closed_rooms_hold_nothing_test.sh`: the wiring (the changer
  made only while open on the screen in use, never for every screen at
  rest; a picture tried put back on any close; made open, it opens; the
  probe armed from its making; the card's picture tied to the row on the
  screen).
- `tests/theme_switcher_keys_test.sh` (real `PickerStage` and `CardRow`
  under `qmltestrunner`): `test_10_a_closed_room_holds_no_picture`, the
  stage hidden lets every card's picture go (status Null), shown again
  the near cards decode theirs again.
- `tests/shell_live_speed_test.sh`: the changer's open to first frame,
  now with its window made at opening, against the room budget.
