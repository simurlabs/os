# 0030. The first keyboard layout always types Latin

- Status: accepted; decision 1 amended by [0078](0078-persian-only-where-the-machine-is-set-up-in-iran.md) (Persian only when installed in `Asia/Tehran`)
- Date: 2026-12-02

## Context

The installer turns the console keymap chosen at install into the
graphical layouts of the login screen and the desktop
(`/etc/simurvan/keyboard.lua`, ADR 0028), through systemd's
`kbd-model-map`. For a keyboard whose letters are not Latin, that table
pairs the layout with US English (`ru` is `us,ru`); the installer kept
only the non-US one and added Persian, so a Russian choice gave `ru,ir`.
The password, typed during the install on the console, is Latin. The
login screen starts on the first layout, so it could not be typed there,
and no Latin layout was left to switch to: a machine that never logs in.
The same holds for Greek, Ukrainian, Bulgarian, Belarusian, Macedonian,
Georgian, Kazakh, Arabic, Khmer, Tajik, Hebrew and Cyrillic Serbian, and for
Persian itself if it were ever the choice. The table is not enough to
tell: it lists Hebrew (`il`) and Cyrillic Serbian (`rs`) alone.

## Decision

1. **The first layout types Latin.** A Latin choice comes first, then
   Persian (`de` gives `de,ir`, as before). Any other choice comes after US
   English (`ru` gives `us,ru,ir`; Persian gives `us,ir`). Hyprland starts
   on the first layout, and the login screen, the lock screen and the
   desktop all read this file.
2. **Latin is a list, not a guess.** `regions::types_latin` holds every
   Latin layout `kbd-model-map` names (Serbian only with a `latin`
   variant). A layout not on the list is taken as not Latin, which only adds
   US English in front of it: the safe side. A unit test runs every line of
   systemd's table and asserts a Latin first layout that keeps the choice.
3. **The console keeps the chosen keymap.** The disk's passphrase is
   typed at the boot screen with the console keymap chosen at install (in
   the initramfs), as during the install. Kernel keymaps for these
   languages start in Latin, so a Latin passphrase types the same way.
   This is proved, not assumed (Test).

Not changed here: a machine installed before this keeps its file
(`/etc/simurvan/keyboard.lua` is the machine's own, ADR 0028); no machine
with a non-Latin keyboard has been installed yet. The lock screen uses the
layout active when it locks; making it switch to the first one is its own
item.

## Test

- Unit: every line of systemd's `kbd-model-map`; Russian, Persian,
  Bulgarian phonetic (variants stay aligned), both Serbians, Hebrew.
- ISO E2E (dual boot, encrypted): installed with `KEYMAP=ru`. The Latin
  passphrase is typed with US English keys at the boot screen and opens
  the disk; the same password typed with US English keys at the login
  screen starts the desktop; `keyboard.lua` is `us,ru,ir`. The other ISO
  E2E keeps a German install (a Latin layout that is not US English) with
  its login.
