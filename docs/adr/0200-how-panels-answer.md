# 0200. How panels answer a person

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Saman, 2026-12-16 18:20: the plain panels (ADR 0198, 0199) look dry,
  in their look and in how they behave; human-computer interaction must be
  carried out in an orderly way beside them.

## Context

Rows changed colour of their text when chosen and nothing else. A key did
its work with no sign it was heard until the system answered; Delete
forgot a device at once; the keys at a panel's foot were the same list
whatever was chosen; an empty list was blank; and when a row was made
again (a level change, a device connecting) the keyboard could fall off
the panel, so the next key closed it.

## Decision

Every panel follows these rules; each new panel is checked against them.

1. Status is always visible. A row the system is working on shows a short
   line running along its foot until the work ends (`components/Feel.qml`).
2. Every action is answered on the row that took it: what just happened
   is said there for 1.8 s ("✓ Connected"), in the success colour.
3. One look for a chosen row everywhere: a quiet square fill
   (`Theme.raised`), a fainter one under the pointer. Never an edge at the
   row's start (Saman, 16:31).
4. Recognition over recall: the keys at the foot are the ones the chosen
   row takes, named for what they will do to it ("Disconnect" on a
   connected device, "Pair" on a new one).
5. Errors are prevented: a key that undoes something (Forget) asks for a
   second press within 3 s; the row turns red and says so; Esc cancels.
6. An empty list says what to do, not only that it is empty.
7. A panel opens with its answer: one large summary line ("2 connected"),
   then the details.
8. Values move, never jump: bars and knobs ease to a new value in half of
   Theme.motion, colours over Theme.motion; none with reduced motion.
9. The keyboard never falls off a panel: when the focused row is made
   again, the same row (or the same device) takes the keyboard back.

Applied now to Bluetooth (all nine) and Sound (3, 8, 9). Wi-Fi, Battery
and every later panel take them in their own ADRs.

## Consequences

- A person sees that a key was heard, what it did, and what keys mean
  now, without remembering the panel.
- Found while doing this: in Sound (ADR 0198) one level step could make
  the rows again and drop the keyboard; rule 9 fixes it.
- Previewed with a stand-in BlueZ whose connect takes 1.2 s, to show the
  busy line; not a real adapter. Sound with PipeWire null sinks.
- Tests: `tests/shell_hci_test.sh` (16 checks, 1 passes before).
