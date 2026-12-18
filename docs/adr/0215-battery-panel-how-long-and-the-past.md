# ADR 0215: Battery says how long first and shows the last six hours

- Status: proposed (2026-12-17)
- Builds on: ADR 0201 (the Battery panel), ADR 0200 (how panels answer a person), ADR 0214 (Display)

## Context

Saman (2026-12-17) asked for the panels to be redesigned one by one in
the draft PR that prepares the desktop shell, Battery after Display. The
panel opened on the percent in large type, while the question a person
asks is how long; the time was a small line beside it with no clock
time; nothing showed how the battery had been used; the power modes did
not say what they do; the charge limit was a word, not a switch; health
was a bare number; and low battery was only a colour.

## Decision

1. The answer first: how long, in large type ("3h 34m left", "Full in
   52m", "Stops at 80%", "Held at 80%", "Fully charged", "Plugged in").
2. Under it the percent, the clock time it lasts until or fills by ("until
   about 05:28"), and the power flowing in or out in watts. The clock
   moves on once a minute while the panel is open.
3. Low is said with what to do: "Plug in soon." at 15 percent and below,
   "Plug in now. The computer sleeps soon." at 5, in the danger colour.
4. The last six hours as a graph from UPower's own history (`GetHistory`
   on the laptop's pack, read on opening and every five minutes while
   open): the charge as a line, the time on power shaded, the stop line
   dashed when the limit is on. Hidden when UPower keeps no history.
5. Under the power mode, one line on what the chosen mode does.
6. Stopping the charge at 80 percent is a switch; a refusal is said in
   red in its place, as before. It still goes through UPower and polkit.
7. Health is a word with the share of the new capacity ("Good · 91%";
   Worn under 80, Replace soon under 60); its details give the capacity
   now and new.
8. The words live in `shell/services/Battery.js`, plain functions tested
   without Quickshell or UPower.

## Consequences

- The panel answers "how long, until when, and how has it gone" at a
  glance.
- Reading the history is one D-Bus call on opening and every five
  minutes while open; nothing runs when the panel is closed.
- `tests/shell_battery_test.sh` and `tests/shell_logic_test.sh` hold it;
  three earlier expectations changed (the percent as the large line, the
  words and watts in the page itself).
- Not checked on real hardware; previews use a mock UPower with a sample
  battery and history. The limit switch through polkit, the keyboard and
  clicks were not tried in the preview.
