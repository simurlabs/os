# ADR 0204: Wi-Fi, calm and whole

- Status: proposed (2026-12-16)
- Builds on: ADR 0187 (sign-in on the page), ADR 0197 (Wi-Fi panel), ADR 0200 (how panels answer a person), ADR 0202 (panels framed like windows)

## Context

The Wi-Fi panel (ADR 0197) packed the network in use into an accent box
with a two-column grid of facts, a row of DNS buttons, a speed-test strip
and a tinted password box. It held everything but read as crowded, and it
did not follow ADR 0200: no result said on the row, Delete forgot at once,
the keys at the foot never changed, and a scan that made the list again
dropped the keyboard.

## Decision

1. The answer first: the network in use as the one large line with its
   signal, and one quiet line under it (ping, band, rate, security). While
   joining it says "Connecting to …" with the running line; when the asked
   network is in use it says "✓ Connected"; an error is said there in red.
2. Live speed down and up, as before.
3. Plain rows (`PanelRow`): DNS steps with Left and Right through
   Automatic, the backend's presets and Your own (Net.setDns still waits
   until the steps stop); Speed test runs on Enter with the running line;
   Share shows the code a phone joins from; Details shows the address on
   its row and the gateway, DNS server, loss, channel and data used on
   Enter.
4. The password or work or school sign-in is asked in place, flat, with no
   tinted box.
5. Networks: `components/WifiRow.qml` is a plain row: number, signal,
   name, one quiet word, a lock where a password is needed. It answers with
   Feel; Delete must be pressed twice within 3 s to forget, the row red and
   saying so; Esc cancels.
6. The keyboard follows the chosen network when a scan makes the list
   again, and never falls off the panel.
7. The keys at the foot follow the chosen row. Nothing in range says
   "R looks again". S, Q, D and 1 to 9 still work from anywhere.

## Consequences

- No hard-coded colours; a theme's palette carries over.
- Tests: eight checks in `tests/shell_hci_test.sh` (fail before);
  `tests/shell_wifi_test.sh` still passes unchanged.
- Not verified on a real Wi-Fi card; previews use the stand-in.
