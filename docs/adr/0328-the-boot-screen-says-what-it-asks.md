# 0328. The boot screen says what it asks

- Status: proposed (2026-12-26)
- Date: 2026-12-26

## Context

The boot screen asks an encrypted disk's passphrase under the Simurgh, in
the login screen's field (ADR 0034, 0072, 0179): a still saffron hairline,
a dot a key, "Caps Lock" under it while Caps Lock is on (ADR 0091), the line
ember after a wrong passphrase. ADR 0083 kept every word off it. Five
things were left unsaid, and each costs a person at the one screen where
nothing else can help:

- **What is asked.** A bird and a line, nothing typed: a first boot after
  the install does not say that the disk's passphrase is wanted.
- **The keyboard it types in.** The passphrase is typed in the console's
  keymap (`/etc/vconsole.conf` KEYMAP, which Plymouth's own initramfs hook
  copies in), not in the layout the desktop uses. A person whose desktop
  layout is another cannot tell which one the boot is typing in.
- **A wrong passphrase.** The ember line alone; the login screen says
  "Wrong password" in words, because colour is not seen by everyone
  (audit UI-6, ADR 0135).
- **After Enter.** LUKS2 derives the key with Argon2 for a second or more,
  and the screen showed nothing at all: the field went, the bird stood, and
  a person could not tell the passphrase was taken.
- **Which disk.** A second encrypted disk is asked after the root, in the
  same field, with nothing to tell them apart.

Plymouth's script reads no file, has no uppercase, and its `Image.Text`
sets text in the one font its hook copies in, hinted, without letter
spacing; every word the field shows is drawn by
`packaging/art/make-boot-art.py` in Inter, as the login screen sets it
(ADR 0091). Plymouth's `Image.Crop` blends the piece onto a blank image
and darkens every edge pixel it copies (seen in Plymouth 24.004: the
partly covered pixels of a cropped letter came out as their coverage
squared), so a word cut from a sheet is not the login screen's word.
Plymouth calls `SetRootMountedFunction` when the root is mounted
(`plymouth update-root-fs --new-root-dir`, which the initramfs sends).

## Decision

1. **Two rows under the line, the login screen's (Hairline.qml).** The
   hint's row, gilt (Caps Lock at 0.85, as before), and the words' row,
   parchment at 0.9, at the login screen's size, tracking and place
   (`Math.max(12, round(dot * 1.55))`, 0.5, under the hint by its height and
   half a dot when the hint shows). Only one thing at a time in the hint's
   row: Caps Lock while it is on; else, while nothing is typed and the
   passphrase is not refused, what is asked; else "Opening" while the disk
   opens.
2. **What is asked: "Disk passphrase"** in the hint's row, gilt at 0.55,
   quieter than Caps Lock, gone with the first key and back when every
   character is taken away. Simurvan's root is the volume the installer
   names `simurvan` (`steps.rs` MAPPER), which systemd-cryptsetup puts in
   its prompt ("Please enter passphrase for disk NAME (simurvan):"). Any
   other disk is named instead, by the NAME in its prompt: the one word
   set in Plymouth's own font, since no image can know it.
3. **The keyboard it types in: the console keymap's letters** past the
   line's right end by a dot, centred on the line, gilt at 0.5, in
   capitals up to the first sign that is not a letter ("us" shows US,
   "de-latin1" DE; at most six). The theme as packaged names none
   (`BOOT_KEYMAP = "";`) and shows none; `simurvan-boot-keymap`
   (`/etc/initcpio/install`, appended after every hook by
   `/etc/mkinitcpio.conf.d/zz-simurvan-boot-keymap.conf`, after the
   installer's `simurvan.conf`) writes the keymap into the initramfs' copy
   of the script, from the same `/etc/vconsole.conf` Plymouth types with:
   only letters, digits, `-` and `_` reach the script's string, else none.
   With no Plymouth or another theme in the image it does nothing. Each
   capital is an image of its own at each size (`tag-<px>-<letter>.png`,
   one cell wide, cut to the capitals' height), never a crop of a sheet.
4. **A wrong passphrase: "Wrong passphrase"** in the words' row, as the
   login screen says "Wrong password", with the ember line, until the next
   key. Nothing shakes (ADR 0179).
5. **After Enter: "Opening"** in the hint's row and a light running along
   the still line: a brighter run of the line itself and a mote on it,
   left to right every 1.6 s, rising and falling with its run, on
   Plymouth's clock. It ends when the root is mounted (fading in 0.4 s),
   at once when another passphrase is asked (a wrong one, or the next
   disk), when Plymouth quits, and after 60 s at most. The bird stays
   still (ADR 0179); the dots and the letters go.
6. **Drawn as the hint is.** `make-boot-art.py` draws "Disk passphrase"
   and "Opening" at each of the hint's sizes, "Wrong passphrase" at each of
   the words' row sizes, and the capitals, with the hint's code (Inter 4.1,
   HarfBuzz shaping, 8x drawn and reduced), and writes the script's tables
   (`script_tables`): each image's box width, ink offset and file, the
   hint's line height, each capital's cell, pen and advance.

## Consequences

- A first boot says what it wants; a person typing on a desktop layout
  other than the console's sees which one the boot types in before the
  first key; a wrong passphrase is said in words; the wait after Enter
  shows the disk opening; a second disk is named.
- 376 more images in the theme, each a few hundred bytes (palette PNGs):
  338 capitals, 13 sizes of each of the two hint words, 12 of the words'
  row. The initramfs grows by them.
- The keymap's letters change only when the initramfs is built again
  (the keymap is baked into it by `sd-vconsole` already, so the same
  rebuild that changes the typing changes the letters).
- A disk other than the root is named in Plymouth's font, not Inter.
- The boot screen is no longer without words (ADR 0083); every word it
  says is the login screen's, or its counterpart for a disk.
- Tests: `tests/boot_passphrase_test.sh` (plymouthd in Xvfb at five sizes:
  every word and letter pixel for pixel, the light moving and stopping, the
  root mounted, another disk, no keymap), `tests/boot_caps_test.sh` and
  `tests/boot_dots_test.sh` (the ask's words beside Caps Lock and the
  dots), `tests/boot_screen_test.sh` (tables, files, the login screen's
  numbers, the hook, the drop-in, the opening's ends).
