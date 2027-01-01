# 0413. One window for the Themes room and the wallpaper changer

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0245 (a surface made once and only shown), ADR 0404 (the Themes room), ADR 0405 (the wallpaper changer), ADR 0410 (the changer is not made on open), ADR 0412 (a room opens with its pictures)

## Context

Each of the two rooms was a layer surface of its own on every screen,
made once and only shown, so at rest the desktop carried two clear
full-screen surfaces for them. ADR 0410 tried making the changer only when
it opens and rejected it: its first frame took 93 ms against the Themes
room's 41. The idle saving that try showed (shell −50 MB, run
53091598516) was confounded by the other changes of that branch.

A clean A/B then measured the changer's window alone: branch
`bench/lazy-changer-on-main` (6908ab91) is main 4b0ea81d with the changer
made on open and nothing else, against main's ISO of 4b0ea81d (run
53093994538), 8 boots a side on one runner (run 53099820825). Over the 7
warm boots of each side (boots 2 to 8; median, then the bench's interval
of the difference):

| measure at idle | main | changer made on open | difference |
|---|---|---|---|
| the shell's resident memory | 489 MB | 469 MB | −20 MB [−46, −9], beyond noise |
| the machine's used memory | 1062 MB | 1024 MB | −38 MB [−56, −4], beyond noise |
| Hyprland's resident memory | 243 MB | 235 MB | −8 MB [−9, −7], beyond noise |
| the desktop's cgroup | 516 MB | 500 MB | −16 MB [−34, +0], within noise |

Boot 1 alone: the shell 458 against 451 MB. What the lazy side saved is
the changer's window and the pictures it keeps; the pictures are what its
next first frame draws (ADR 0412), so they stay.

## Decision

1. **The two rooms are two parts of one window per screen**
   (`shell/launcher/appearance/PickerRooms.qml`, namespace
   `simurvan-rooms`), made once with the rest like the menu and only
   shown. It is open, on top and takes the keyboard while either room is
   open on its screen (Ui never opens both); closed, it is clear, under
   every window and takes no keys, as each room's own window was.
2. **Each room is an Item** (`ThemeRoom.qml`, `WallpaperRoom.qml`) told
   whether it is open, with its own veil, row, keys and probe, unchanged
   otherwise: a closed room still keeps its next first frame (ADR 0412),
   and opening a room makes nothing, so its first frame costs what it did.
3. **The saving is claimed only from its own bench** (Measured, below):
   an A/B of this branch's ISO against main's on the login bench, the same
   measures as above; the live speed test still says each room's open to
   first frame on every run (ADR 0407).

## Measured

Run 53106693316: this branch's ISO (7438c642 with this change) against
main's ISO of 7438c642 (run 53099728140), 8 boots a side on one runner;
over the 7 warm boots of each side (median, then the bench's interval of
the difference):

| measure at idle | main | one window | difference |
|---|---|---|---|
| the shell's resident memory | 498 MB | 468 MB | −30 MB [−45, −6], beyond noise |
| the machine's used memory | 1054 MB | 1017 MB | −37 MB [−67, −10], beyond noise |
| Hyprland's resident memory | 244 MB | 236 MB | −8 MB [−16, −7], beyond noise |
| the desktop's cgroup | 537 MB | 505 MB | −32 MB [−48, −10], beyond noise |

Boot 1 alone: the shell 557 against 469 MB. The boot, the login and the
desktop's round trips, before and under pressure, moved within noise. The
pressure test's app grew 47 MB further (2951 to 2998 MB) and lived 1.2 s
longer before systemd-oomd stopped it, beyond noise: the memory given
back is what it took; the desktop's round trip under pressure stayed
within noise (p95 40 against 42 ms).

The live speed test on this branch (Tests on 485c3050, arch-1) read the
Themes room at p50 33 / p95 36 ms and the changer at p50 33 / p95 35 ms
over 10 opens each: no added open time.

## Consequences

- One layer surface, with its buffers in the shell and in the compositor,
  is gone from every screen at rest.
- A room's open time is held by the live speed test as before; main's
  7438c642 read the Themes room at p50 42 / p95 43 ms and the changer at
  p50 40 / p95 43 ms over 10 opens each (run 53099728163).
- `tests/rooms_one_window_test.sh` holds the wiring; the rooms' own tests
  read the rooms as Items.

## Not decided here

- Whether the Fingerprint room joins the same window.
