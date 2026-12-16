# ADR 0208: Quieter panels

- Status: proposed (2026-12-16)
- Builds on: ADR 0187 (panel marks and keys), ADR 0200 (how panels answer a person)
- Changes: ADR 0187 (the mark and the key in the header go)

## Context

Saman (2026-12-16): every panel had become busy; they should be simple and
clean. Each header carried an icon on a coloured square and the panel's key
as three boxed chips; each foot carried a line and boxed keys, even for a
person using the mouse; Wi-Fi numbered every network; the notification
centre drew a letter mark, a count and an x for every app.

## Decision

1. A header is the back arrow (on a page opened from another), the title
   and an optional control. The panel's key stays in the menu and the keys
   panel.
2. The keys at a panel's foot show only once the keyboard is in use: a
   panel opened by its key (the shell's `toggle`, `open`, `notifications`),
   from bar mode, or any key pressed in it. A click opens it without them.
   They are quiet words with no boxes and no line above.
3. Wi-Fi's network numbers (1 to 9 join) show under the same rule.
4. The notification centre names each app in quiet words, with no mark, no
   count and no x; the number before an action shows under the same rule.

## Consequences

- Keyboard reach is unchanged: every key still works whether its hint shows
  or not, and the first key pressed brings the hints back.
- Not verified on real hardware or with a real pointer: the previews open a
  panel through the shell's IPC with the key flag left off to stand for a
  click.

## Tests

`tests/shell_hci_test.sh` gains 7 ADR 0208 checks (48 in all; the 7 fail
before). `tests/shell_sound_test.sh` keeps its check that the hints are as
tall as their lines, read on the new height.
