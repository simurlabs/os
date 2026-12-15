# 0176. Limine's menu is the boot screen's night, with the Simurgh and no name

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Supersedes: the look of [0023](0023-dual-boot-free-space-and-boot-look.md)
  decision 4 (the Chini colours, the cobalt branding *Simurvan*, the
  wallpaper of the name in Libron on milk glaze) and the same look on the
  ISO's Limine ([0026](0026-iso-boot-look.md), its amendment of
  2026-12-01, and ADR 0021's ISO amendment). Their bodies are not edited.
- Keeps: 0023 decision 4's mechanism (the look is written by Simurvan, its
  wallpaper on the EFI partition, the validator accepts exactly its values,
  an admin's value of a look option is theirs, ADR 0131) and ADR 0147's
  pinned wallpaper on the ISO.

## Context

Limine's menu shows only when a key is held at start or when another
system is beside Simurvan (ADR 0023 decision 3), but when it shows it was
the last screen still in the Chini look: milk glaze `#F6F3EC` with the word
**SIMURVAN** in a large serif, cobalt text, and Limine's own version in the
header. Every other screen from power-on to the login is Zafaran night
(`#1A1D24`) with the gilt Simurgh (ADR 0070, 0072). Saman asked
(2026-12-15) that the old look never show again, and that the menu be
modern and minimal: the night, the Simurgh, no big word.

## Decision

1. **The night.** `backdrop: 1A1D24`, the colour Plymouth's script paints
   (`simurvan.script`). `term_background: FF1A1D24` is fully transparent:
   Limine draws the wallpaper as it is, never dimmed by a veil, and the
   night stays the backdrop. Palette 0 (black) is the night.
2. **The Simurgh, no word.** The wallpaper (`/usr/share/simurvan/boot/limine.png`,
   on the EFI partition as `/limine/simurvan.png`) is 320x720: the
   Simurgh of `docs/assets/simurgh/simurgh.svg`, 144 px tall, lit as the
   boot screen lights it (gilt at the head and wings, saffron through the
   body, cooling to ember `#A8894A` at the tail), in a soft saffron halo
   (strength 0.55, blur 14, blurred in floats and dithered so the night
   shows no rings). Every other pixel, the whole edge included, is
   `#1A1D24` exactly, so the centered picture has no edge on any screen.
   Limine never scales a centered wallpaper and centres its entries
   vertically, so the bird sits a fixed 244 px above the middle: clear of
   every line of text from 1280x720 to 4K with two to seven entries (the
   font doubles from 2560x1440). `packaging/art/make-boot-art.py` draws it
   (no font any more); `boot-art.sha256` pins it.
3. **No name, no version.** `interface_branding:` is set and empty: no
   *Simurvan* header, and not Limine's own version string either (an
   unset branding shows it).
4. **Saffron text.** Entries saffron `#D9B66C` (`term_foreground`); the
   selected entry a saffron bar with night text (Limine's reverse video);
   bright text gilt `#F0D79C`; the help colours `B4AFA5` and `D9B66C`;
   `term_palette 1A1D24;E07A6A;8FBF9A;E3A15A;D9B66C;A8894A;B4AFA5;E9E4DA`,
   `term_palette_bright B4AFA5;E07A6A;8FBF9A;F0D79C;F0D79C;D9B66C;7FB8B0;F7F3EA`.
   Every text colour is at least 4.5:1 on the night (WCAG AA). The look
   grows from 12 options to 14 (`interface_help_colour`,
   `interface_help_colour_bright`); the help line stays hidden and `terse:
   yes` stays.
5. **The ISO's menu is the same.** `iso/limine-iso.sh` writes the same 14
   values (the wallpaper with its BLAKE2b, ADR 0147).
6. **Installed systems move to it.** The Chini values are kept as
   `LOOK_BEFORE`: a config carrying them is read as Simurvan's look, not
   as the admin's, and is written again in the night by the next write
   (`simurvan boot config`, an update's kernel, a rollback). Every write of
   a config with the look also puts the wallpaper the package ships on the
   EFI partition (best effort after the config is in place), so the
   colours and the picture change together. A Chini value an admin sets
   again on top of the night is theirs and stays.

## Consequences

- The menu, when it shows, is the boot screen's night with the bird above
  the entries; nothing of the Chini look or of Limine's name is left.
- The Plymouth and login-screen images are unchanged byte for byte.
- `tests/limine_menu.py` checks the committed files (backdrop, no veil,
  edge pixels, clearance on the common screens, contrast) without PIL;
  `tests/iso_limine_test.sh` compares the ISO's look with `limine.rs`'s.

## Rollback

Put the Chini values back as `LOOK` (and in `iso/limine-iso.sh`), the old
wallpaper back in `make-boot-art.py`, and swap `LOOK_BEFORE` for the night's
values: installed configs are then written again in the Chini look.
