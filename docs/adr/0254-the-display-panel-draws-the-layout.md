# ADR 0254: The Display panel draws the layout

- Status: proposed (2026-12-21)
- Date: 2026-12-21
- Builds on: ADR 0189 (a change is tried before it is kept), ADR 0150 (a neighbour stays beside a rescaled screen), ADR 0160 (the lid), ADR 0203 and 0214 (the Display panel), ADR 0238 (modes up to the native one), ADR 0246 (one family of panels)
- Changes: ADR 0214 decision 6 (the map only with two screens or more): the drawing is always there; ADR 0189 decision 3 (one screen per try): a try may carry the whole layout; ADR 0160 decision 1: the lid's watch also keeps off the screens the person turned off

## Context

Saman (2026-12-21): "redesign the display panel once and for all,
consider multi monitors and everything, best modern fast UI, most optimal
implementation", then "make an incredible and awesome panel for this".

The panel changed one screen at a time: its mode, rate, scale and
rotation. With two or more screens a person also needs to say where each
one is, which one is the main screen, which is off, which shows a copy of
another, and, on a screen that takes it, variable refresh. Each of these
changes more than one screen at once (moving one moves its neighbours;
turning one off can leave the others with nothing), so a try of one
screen at a time cannot express them, and a revert of one screen cannot
put them back.

## Decision

1. **The layout is the panel's picture.** Under the screen's name and
   summary, the screens are drawn as they are laid out, each to its true
   proportion (its logical size: the mode over the scale, turned), with
   the desktop's own wallpaper decoded once at 320 pixels wide (the
   theme's base and accent when there is none), a strip where the bar is,
   its number, its name, its size and rate, "Main" on the main screen and
   "Also on …" on a screen others copy. One screen is drawn too. Screens
   that are off or show a copy have no place: they sit in a tray under the
   drawing, each with its number and state ("Off", "Off while the lid is
   closed", "Copy of Dell"). The drawing is never mirrored right to left:
   left is left on every desk.
2. **Moving a screen.** Dragged with the pointer, a screen follows it; an
   outline shows where it will land; let go, it snaps edge to edge beside
   another screen (at the other's start, centre or end) and glides there.
   With the keyboard, Shift and an arrow move the chosen screen to the
   next such place that way; Left and Right choose a screen, M makes it
   the main screen, I shows each screen's number on the screen itself for
   a moment. Every move goes through one function (`Display.settle`) that
   keeps the layout whole: no two pictures overlap, every picture touches
   another along an edge, a screen moved lands where it was dropped
   (beside the screen it touches there) while the others close up the
   place it left in their own order, a screen beside another before a
   change stays beside it as that one grows or shrinks (as ADR 0150), and
   the layout starts at 0,0.
3. **The chosen screen's settings.** Use this screen (on or off), Main
   screen, Shows (its own picture or a copy of another screen with its
   own), Resolution, Refresh rate, Text size, Rotation and, only where
   hyprctl says the screen takes it, Variable refresh (Off, On, Full
   screen only). Choices stay chips (ADR 0214), the name at the start of
   the row and the chips beside it.
4. **Never no screen.** The panel will not turn off, or make a copy of,
   the last screen with a picture of its own, and says so. A built-in
   screen the lid turned off (ADR 0160) is the lid's: the panel shows it
   as "Off while the lid is closed" and does not turn it on.
5. **One try for the whole layout.** Every change, on every screen,
   gathers into one draft; the strip under the drawing says "Nothing
   changes until you try it" with Undo and Try, and the summary says what
   will change ("120 Hz to 60 Hz, 1 other screen changes"). Try (Enter,
   A) runs `simurvan monitors try --layout JSON` with only the screens
   that change and the main screen when it changes. While tried, the strip
   counts down from 15 seconds with a line that empties on the render
   thread; Enter keeps, Esc puts back, and it goes back by itself (ADR
   0189). The strip keeps its height in every state, so nothing under it
   moves.
6. **`simurvan monitors try --layout`** checks the whole layout before it
   changes anything: every name, mode and scale from that screen's own
   list (ADR 0238 caps stay), at least one screen on with its own picture,
   a copy only of a screen with its own picture (not itself, not a copy),
   the main screen on with its own picture, no two pictures overlapping,
   every picture touching another along an edge, variable refresh 0 to 2
   and only on a screen that takes it. It writes one trial with the rules
   that put every changed screen back, starts its revert, then applies the
   new rules in one `hyprctl eval`, in a safe order: screens with their
   own picture first, then copies, then the ones turned off. A new main
   screen gets workspace 1 moved to it now (put back by the revert).
   `simurvan monitors try OUTPUT --mode … --scale …` stays as it was.
7. **What a keep writes.** The panel's own block of
   `~/.config/simurvan/monitors.lua` (ADR 0189) gets, per changed screen,
   its rule (with `mirror` and `vrr` when set, and the mode it was given
   even while it is off, so it comes back as chosen); for a screen turned
   off, `simurvan.monitors.off["NAME"] = true` instead of a rule that
   turns it off; and `hl.workspace_rule({ workspace = "1", monitor =
   "NAME", default = true })` for the main screen. A screen turned back on
   loses its mark. Nothing outside the block changes. A trial written
   before this decision still reverts and keeps.
8. **Off only while another screen is on.** `hypr/lid.lua` watches the
   screens marked off as it watches the lid: one of them is turned off
   only while another screen stays on, and when none other is left, every
   screen comes back by reading the config again. It acts at once on every
   start, config read and screen plugged in or out, without waiting for
   logind. The login screen's Hyprland passes no marks and is unchanged.
9. **`simurvan monitors list`** adds each screen's `mirror` (by name),
   `vrr` (0 to 2; "Full screen only" read from the block, since hyprctl
   says only whether it is on now), `vrr_capable`, `main` (the block's,
   else the screen showing workspace 1, else the one at the top left),
   `turned_off` (off and marked by the panel) and `focused`. A screen that
   is off is offered back at its largest mode and a whole scale when
   hyprctl gives it no size.
10. **Fast.** The page is built only while open (ADR 0246); the screens
    are read once, asynchronously, and again only when a screen is
    plugged in or out or the config is read (Hyprland's events, 400 ms
    apart at most). A tile per screen is made once and kept while the
    drafts change; tiles glide with XAnimator and YAnimator and press
    with ScaleAnimator, on the render thread; no animation runs script per
    frame and nothing animates a size by layout. The identify cards exist
    only while shown.

## Consequences

- A docked laptop, a desk with three screens, a projector showing a copy
  of the laptop: each is arranged, tried and kept in one place, and put
  back by itself if the picture is lost.
- A screen marked off flashes on for a moment at each config read before
  the lid's watch turns it off again.
- The rules a try sends with `hyprctl eval` last until the config is read
  again, as before; a keep writes them to the file, which Hyprland reads.

## Not in this decision

- The login screen's choice of screen (ADR 0160 decision 5) and its
  layout: the person's layer is not read there.
- Colour (10-bit, HDR, ICC), and a different wallpaper per screen.
- A screen turned off during a trial (not yet kept) is turned off by the
  rule the try sends, not by the lid's watch: unplugging the other screen
  in those 15 seconds leaves none until the revert.

## Test

- `simurvan-cli` unit tests (`monitor_panel`): the list's main, copies,
  variable refresh and focus; the block read back; a layout never all
  off; a screen turned off goes last and is marked; the main screen; a
  copy; overlaps and gaps refused; variable refresh only where taken;
  every choice from the screen's own list; keep's lines by key; an older
  trial file; every Hyprland function the try sends is in Hyprland's own
  API (its stubs in `tests/fixtures`).
- `tests/shell_logic_test.sh` (`Display.js`): logical sizes, snap, nudge,
  settle (grown neighbour, a screen dragged past or on top of the
  others, off screen, 0,0), box, numbers, the layout
  JSON, states and the pending line.
- `tests/lid_test.sh`: a screen marked off goes off with no lid, never
  leaves no screen, and the lid and the marks together.
- `tests/shell_display_test.sh`, `tests/panels_e2e_test.sh` and the VM
  guest (`tests/e2e/panels-guest.sh`): the page's parts, and a layout
  try, its revert and a refused all-off layout in the VM guest's session
  (run by CI).
- Not checked: real multi-screen hardware, variable refresh, mirroring and
  workspace 1's move on a real GPU; the previews are drawn with stand-in
  screens.
