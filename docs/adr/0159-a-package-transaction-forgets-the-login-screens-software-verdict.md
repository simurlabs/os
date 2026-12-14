# 0159. A package transaction forgets the login screen's software verdict

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: [0036](0036-client-software-rendering-and-draw-watchdogs.md) (how long software rendering is kept for a GPU) and [0133](0133-what-the-greeter-writes-reaches-a-session-only-checked.md) (what the pacman hook empties)
- Fixes audit RX-UI-4. Does not edit 0036 or 0133.

## Context

When the login screen's layer is not on the screen within 20 s,
`bin/greeter` writes `drew-nothing` for this GPU; the next start runs the
clients in software and, drawn or not, writes `software` for this GPU.
`software` was forgotten only when the GPU changed. `bin/session` then
forces software rendering on the desktop as well.

Causes of one start that draws nothing are not all the GPU's: a Qt or QML
regression in an update (fixed by the next one), or a slow first start
after `90-simurvan-greeter-cache.hook` emptied the caches (QML and shaders
compiled again). Each pinned software rendering, on the login screen and
the desktop, for as long as the machine kept its GPU. `simurvan doctor`
said how to undo it by hand; nothing undid it by itself.

## Decision

1. **The pacman hook forgets the verdict.** `90-simurvan-greeter-cache.hook`
   removes `software` and `drew-nothing` in `/var/lib/simurvan/greeter`
   with the caches, after every package transaction. The start after an
   update tries the GPU again with the Qt, Mesa and Simurvan now installed.
2. **The fallback is unchanged.** When that start draws nothing, the text
   login takes tty1 for that start and the next one retries in software
   and keeps it, as before. VMware's GPU (vmwgfx) draws in software
   whatever the verdict.
3. **The wait is unchanged.** Considered: a longer wait on the first
   start after the caches were emptied. Not taken: the ISO E2E's watchdog
   stage (`tests/e2e/gpu-guest.sh`, stage 1) is such a start and holds the
   "drew nothing" line to within 30 s of greetd's start; a longer wait
   needs its own decision and E2E run.

## Consequences

- Software rendering is kept at most until the next package transaction:
  on a rolling system, days rather than the life of the GPU.
- A machine whose GPU really does not draw (rare: VMware is caught by its
  driver) sees the text login once after a package transaction before
  software is kept again; a login is always possible.
- `simurvan doctor`'s hint says the next package transaction tries the GPU
  again too; `docs/ISO.md` says so.
- Tests: `tests/greeter_trust_test.sh` runs the hook's own command on a
  copy of the directory (cache, `software`, `drew-nothing` gone;
  `cache-gpu` kept; links not followed); `tests/greeter_test.sh` runs it
  between starts: kept software, then the hook, then a start with the GPU.
