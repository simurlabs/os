# 0163. The cover's pictures are taken within a bound

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Adds to: [0133](0133-what-the-greeter-writes-reaches-a-session-only-checked.md) decision 3, whose body is not edited
- Fixes audit RX-UI-8.

## Context

ADR 0133 says a compromised greeter "can no longer hang a login". Its
decision 3 has `bin/session` copy every `cover-*.ppm` and `strip-*.ppm`
in `/run/simurvan/cover`, which the greeter can write, each with
`timeout 2 cp`, and check the size only after the copy. A directory of
2000 valid 1x1 pictures held the start of Hyprland about 37 s, and every
copy stayed in the person's runtime directory. The login was slowed, not
hung, but without a bound on how much.

## Decision

1. **At most 16 pictures are taken.** CoverGrab.qml writes two a screen,
   so 16 covers eight screens. The rest are left behind; a screen whose
   pictures were not taken gets its cover drawn by the shell, the same
   pixels (ADR 0079).
2. **Each is under 128 MiB before it is copied** (`stat` of the source),
   the same limit ADR 0133 checks on the copy, which is still checked.
3. **All within 3 s.** The copy loop stops when 3 s have passed since it
   began; the login then goes on with what was taken.

## Accepted residual risk

- A compromised greeter can still add up to about 3 s to one login, and
  choose which of its pictures are taken. ADR 0171 says what more it can
  do through greetd.
- The 3 s are counted in whole seconds (`SECONDS`), so the bound is 3 to
  4 s.

## Consequences

- `tests/greeter_trust_test.sh` fills the directory with 2000 pictures
  and checks the login starts within 6 s with at most 16 taken.
