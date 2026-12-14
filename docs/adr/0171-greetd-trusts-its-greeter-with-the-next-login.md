# 0171. greetd trusts its greeter with the next login

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Adds to: [0055](0055-the-login-safety-net-trusts-nothing-of-the-greeter.md) and [0133](0133-what-the-greeter-writes-reaches-a-session-only-checked.md), whose "trusts nothing of the greeter" is about what root reads from the greeter's files; neither is edited
- Fixes audit RX-UI-9.

## Context

ADR 0055 and ADR 0133 bound what root does with what the greeter user
writes: one checked record, caches checked before use. Their residual
risk lists software rendering and the cover's pixels. That reads as if a
compromised greeter could do little more. It can do much more, through
greetd itself, by design: greetd's IPC lets the greeter answer the PAM
conversation and choose the session command and its environment.
Simurvan's greeter calls `Greetd.launch(["/usr/share/simurvan/bin/session"],
["SIMURVAN_ENTER_AT=…"], false)` (`shell/greeter/Greeter.qml`).

## Decision

1. **Said plainly.** The greeter user is trusted with the next login. A
   greeter running code of an attacker's can read every password typed on
   the login screen, and start the person's session with any command and
   environment it likes (`LD_PRELOAD` among them), so it owns the next
   person who logs in. This is greetd's model, not a Simurvan choice, and
   no change to the greeter's files narrows it.
2. **What keeps it small** is what keeps the greeter from being taken:
   it runs as its own user, `greeter`, and what it reads from disk beyond
   the system's own files is its own records and caches (ADR 0133). That
   boundary, not root's checks of its records, is what protects the next
   login.
3. **Reviews of the greeter** treat any code path that lets input from
   outside the greeter (a file another user writes, a device, the
   network) reach the greeter's process as able to steal the next login.

## Accepted residual risk

- A compromised greeter keeps the passwords typed into it and controls
  the next session's start, as decision 1 says. ADR 0055's and ADR 0133's
  lists are about root's side only.

## Consequences

- The residual risk of the login screen is no longer read as limited to
  rendering and the cover's pixels.
