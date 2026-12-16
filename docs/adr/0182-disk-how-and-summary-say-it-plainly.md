# 0182. Disk, How and Summary say it plainly

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Amends the look of [0069](0069-the-summary-replaces-the-typed-disk-path.md)'s
  *Summary* and of the disk map; its decisions (lists and buttons, Enter
  alone never going on, the two confirmations) are unchanged, and so are
  every answer and every step of the install.

## Context

Saman ran the console installer in a VM and photographed *Disk*, *How*
and *Summary*. The journey was right; the screens were not calm:

- **Disk.** A virtio disk has no model, so it was called "Disk · 30 GB",
  its kernel name far off at the card's right edge. The map was a tiny
  grey square and a heavy white bar, and the words under it were one
  run-on line that did not say which part of the bar was which. The card
  ended in empty rows.
- **How.** "How should Simurvan go onto Disk?" read oddly once the disk is
  called "Disk". The way the disk does not offer was a grey sentence
  wrapping under the selected row as if it belonged to it ("Not next to
  what is there: no free space (20.0 GiB needed): make room with ...").
  The disk screen said GB, this line GiB.
- **Summary.** Ten rows of one kind: "Your name" and "User" said the same
  person twice, "(looks after this computer)" meant administrator, the
  keyboard was a keymap code (`us`). The Now/After maps had the same
  unlabelled bars. The key captions under it, dusk on night, were hard to
  read on a real screen. At 80x25 the card was cut before its buttons.

## Decision

1. **A disk is named by what it is.** Its model when it has one; else how
   it is attached, from lsblk's `TRAN` or, without one, its kernel name:
   *Virtio disk*, *NVMe drive*, *USB drive*, *SATA disk*, *SCSI disk*,
   *Memory card*, *Removable disk*, else *Disk* (`disk_map::name`,
   presentation only: nothing new is probed). The kernel name (`vda`)
   follows the size, dim, on the same row.
2. **The map is a bar with a legend.** The bar is drawn in lower half
   blocks (`▄`), one cell between stretches, to scale as before. Under it
   the legend names every stretch in the bar's order: a two-cell swatch in
   the stretch's colour, what it is, its size (`▄▄ start-up 1 GB    ▄▄
   Linux "simurvan" 29 GB`). A legend too wide for the card breaks between
   entries, never inside one. Words whose colour is too dim on the card
   (start-up, free, unformatted) are written in parchment; the swatch keeps
   the colour.
3. **One unit system.** Sizes on Disk, How and Summary are the disk
   screen's: binary, written `GB`/`TB`/`MB` (`disk_map::size`). How no
   longer shows the core's `GiB` reason.
4. **How asks about "this disk".** *How should Simurvan use this disk?*,
   the disk's name and kernel name under it. A way the disk does not offer
   is a row that cannot be chosen, after the ones that can, with its
   reason on the same line and cut to fit (`Install next to what is
   there — needs 20 GB of free space`; *needs a GPT partition table (this
   disk is MBR)*; *needs 20 GB free, the most here is 8 GB*; *its partition
   table could not be read*; *an old LVM volume is active on it*). An empty
   disk shows no such row: there is nothing on it to keep. Under the ways,
   one line says what the selected one does to what is there.
5. **Summary in three groups.** A saffron group name with a hairline to
   the card's edge: **Storage** (Disk, Install, Encryption, then the Now
   and After maps with their legends), **You** (Full name, Username with
   *(administrator)*), **This computer** (Computer name, Time zone,
   Keyboard by its name: `us` is *English (US)*, a keymap without a name
   keeps its code). Labels in parchment in one column, values in linen.
   The erase is one clay line naming the disk with its kernel name
   (*Everything on Virtio disk · 30 GB (vda) will be erased.*), in shorter
   words when a long model would not fit. The buttons sit under the
   labels' column, four cells apart, the unfocused one parchment on its
   cap.
6. **Summary fits the screen.** On a short console the summary drops, in
   this order, the opening line, the maps, the blank rows between groups,
   and the blank row before the buttons, until it fits; on a screen of 30
   rows or more it keeps room for a small Simurgh first. The erase line
   and the buttons are always on screen (80x25 included).
7. **Key captions are parchment** on every screen; *Summary*'s arrows are
   `← →` with a space, so they do not run together in the console font.

`--render DIR` also writes Disk, How and Summary cell by cell
(`c-*.cells`, `c-*.txt`) at 170x48, 160x45, 240x67 (the consoles
`console-font` gives 1366x768, 1920x1080 and 3840x2160) and 80x25, with a
VM's virtio disk, for `packaging/console-font/screen.py`.

## Consequences

- Reviewers see the three screens as the console draws them without a VM.
- Tests: `a_disk_without_a_model_is_named_by_how_it_is_attached`,
  `how_says_why_a_way_is_not_offered_on_one_line`,
  `the_summary_is_grouped_and_whole_on_every_console`,
  `the_key_captions_are_legible` (each fails on the code before),
  `the_legend_pairs_each_stretch_with_its_colour`. Changed
  expectations: the whole-flow test reads the new erase line and
  encryption row, the free-space test the new line under the ways.
- The e2e flow is unchanged: the same keys reach the same screens.
