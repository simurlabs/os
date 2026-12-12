# 0133. What the greeter writes reaches a person's session only checked; its caches last until the next update

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Amends: [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) decision 5 (how long the greeter's caches are kept), [0079](0079-the-covers-first-frame-is-the-login-screens-picture-of-it.md) (where the shell reads the cover's pictures)
- Builds on: [0055](0055-the-login-safety-net-trusts-nothing-of-the-greeter.md) (nothing of the greeter's is trusted). Does not edit 0055, 0076 or 0079.
- Fixes audit UI-4.

## Context

ADR 0055 treats code running as the user `greeter` (Hyprland, Quickshell,
Qt, Mesa and their parsers, reachable from the login screen) as possibly
hostile. Three things it writes were used later as if they were not:

1. Its caches (Qt's compiled QML, Mesa's shaders, fontconfig's) are kept
   in `/var/lib/simurvan/greeter/cache` from boot to boot (ADR 0076
   decision 5) and emptied only when the GPU changed or a start drew
   nothing. Suspected, not verified: a compiled QML file can be made to
   match its source, so a one-time compromise would run again at every
   boot, in the process that receives every password.
2. `bin/session`, as the person, read `/var/lib/simurvan/greeter/software`
   with `cat`: a FIFO there hung every login, a link was followed, and its
   line forced software rendering.
3. The shell decoded `/run/simurvan/cover/cover-*.ppm` (ADR 0079) on its
   GUI thread before its first frame, whatever the file held, and could
   read a file the greeter swapped after any check.

## Decision

1. **The caches last until the next package transaction.** The pacman
   hook `90-simurvan-greeter-cache.hook` (any package installed, upgraded
   or removed) runs, as root, `rm -rf --one-file-system
   /var/lib/simurvan/greeter/cache` (rm follows no link, the named one
   included). The login screen's next start makes them again. They stay
   persistent between updates: the second start's speed (ADR 0076) is
   kept.
2. **The software verdict is read as untrusted.** Only a regular file,
   never a link, FIFO or device, of at most 4 KiB, read with a 1 s bound;
   its first line must name this GPU (`client-env --gpu`).
3. **The cover's pictures reach the shell only as a checked copy.**
   `bin/session` copies `cover-*.ppm` and `strip-*.ppm` (`cp -R
   --no-dereference`, 2 s bound: a FIFO or link swapped in is copied as
   one, never read) into `$XDG_RUNTIME_DIR/simurvan-cover` (0700, made new
   at every login; a private `mktemp -d` without a runtime directory) and
   keeps a copy only when it is a regular file holding a binary PPM: `P6`,
   width and height of 1 to 16384, maxval 255, its size exactly the header
   plus 3 bytes a pixel, at most 128 MiB. The shell reads only that
   directory (`SIMURVAN_COVER_DIR`), so a file the greeter changes later is
   never read, and what reaches Qt's decoder is a well-formed PPM (Qt picks
   its PPM reader by the `.ppm` name and the `P6` content).
4. **The decode stays on the GUI thread.** The finding proposed an
   asynchronous decode. With 3, the bytes are a PPM of a bounded size,
   decoding it is a copy, and ADR 0079's first frame is that picture only
   because it is decoded before the frame; decoded on a thread, the first
   frame would be the cover drawn (the same pixels, slower). The
   remaining cost is bounded by 3's size limit and Qt's 256 MB allocation
   limit.

## Accepted residual risk

- A compromised greeter can force software rendering for this machine's
  GPU (a slower desktop, said by `simurvan doctor`), make the shell draw
  its cover instead of the picture, or put chosen pixels of a valid PPM
  on the cover's first frame for at most the cover's own time. It can no
  longer hang a login, steer a read through a link, or keep its caches
  past the next update.
- Between updates its caches are still read by its own next start: the
  same reach its records already have (ADR 0076 decision 5), now bounded
  by the next update instead of the next GPU change.

## Consequences

- `tests/greeter_trust_test.sh` runs `bin/session` against a FIFO, a
  link and an oversized verdict, and against good and bad pictures (short,
  long, oversized, gray, 16-bit, PNG, `part-`, link, FIFO), with and
  without a runtime directory; and runs the hook against a stand-in root.
- A login copies the cover's pictures once (the size of the screens, on
  tmpfs).
