# ADR 0264: Bluetooth pairs through the person

- Status: proposed (2026-12-22)
- Date: 2026-12-22
- Amends: ADR 0199, ADR 0212 (pairing from the Bluetooth panel)
- Changes: new `crates/simurvan-cli/src/bt_agent.rs` (`simurvan bluetooth agent`), new `shell/services/BtAgent.qml`, `shell/panels/pages/BluetoothPage.qml`, `shell/services/Bt.js`, `shell/shell.qml`; tests `crates/simurvan-cli/tests/bt_agent.rs`, `tests/shell_bluetooth_test.sh`, `tests/shell_logic_test.sh`

## Context

Saman, on the Acer Nitro 5 (Intel AX201, 2026-12-22): pairing with a
phone or another device fails.

BlueZ pairs only through an *agent*, a program on the bus that answers
its questions: a phone shows a six-digit code and waits for this
computer to say it sees the same one (numeric comparison); a keyboard
wants a code typed on it; an old device wants a PIN; a phone that starts
the pairing itself asks whether to allow it. The panel called
Quickshell's `pair()`, which only calls BlueZ's `Pair`. Nothing in
Simurvan registered an agent, so BlueZ refused every pairing that needed
one, which is every phone, and the panel said nothing when it failed.
Pairing also ran while the adapter was still looking for devices, which
makes many adapters (the AX201 among them) time out.

## Decision

1. **Simurvan has its own agent: `simurvan bluetooth agent`.** It
   registers at `/org/simurvan/bluetooth/agent` with the capability
   `KeyboardDisplay` (it can show a code and take one, so every pairing
   method works) and asks to be the default agent. It answers all of
   `org.bluez.Agent1`. It registers again whenever bluetoothd starts
   again (an update, `simurvan system bluetooth-restart`), and leaves
   BlueZ when its stdin closes. Written with zbus 5 (pure Rust, no C
   library), only in simurvan-cli.
2. **It never decides for the person.** Each question goes to the shell
   as one JSON line and waits up to 60 s for `<id> yes [value]` or
   `<id> no`; no answer is `org.bluez.Error.Canceled`, no is
   `org.bluez.Error.Rejected`. A device the person says yes to is
   trusted, so it reconnects later without asking again. A service asked
   for by a device already paired is allowed; an unpaired one asks.
3. **The shell keeps it running from its start** (`BtAgent`), so a phone
   can start pairing while no panel is open, and starts it again after it stops: 3 s, then twice as long
   after each stop before it was ready, up to 5 minutes, so a machine
   with no system bus (a container, CI) does not start it every 3 s. A question opens the Bluetooth panel at a card that
   shows the code large, in two groups of three as a phone does, with
   Pair and Cancel (Enter, Esc); a PIN or code is typed in the card; a
   code to type on a keyboard is shown until it pairs.
4. **The panel stops looking before it pairs**, and says on the row when
   a pairing ends without pairing, with what to try.
5. **Held by tests.** `crates/simurvan-cli/tests/bt_agent.rs` runs the
   real command against a stand-in BlueZ on a private `dbus-daemon`: it
   registers as the default `KeyboardDisplay` agent, passes the phone's
   code and name to the shell, and BlueZ hears yes (the device trusted),
   Rejected and Canceled. The shell tests read the panel and run the
   card's words.

## Consequences

- Phones, keyboards, headphones and old PIN devices pair from the panel,
  and a phone can pair from its own Bluetooth screen once this computer
  is visible (V).
- One more crate family in simurvan-cli's tree (zbus and its async-io
  runtime); no new package on the system.
- Not verified on a real phone in this change: the stand-in BlueZ holds
  the protocol, Saman's Nitro 5 is the first real check.

## Review (2026-12-23)

- A pairing question keeps the keyboard: the page's first focus stop is
  the question (its field, else Pair, else Done for a code only shown)
  while one is asked, so the panel's focus after loading no longer moves
  to the Bluetooth switch, where Enter would turn Bluetooth off.
- A pairing question closes the Simurvan menu before it opens the page,
  so the menu cannot cover the question or keep its keys.
