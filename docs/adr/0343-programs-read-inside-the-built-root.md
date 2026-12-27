# 0343. Programs are read inside the built root

- Status: accepted
- Date: 2026-12-27

## Context

Every ISO build holds its built root to `packaging/programs.tsv`
(ADR 0324): each program the desktop runs must be in `/usr/bin` of the
root the install unpacks. The check tested `-x "$tree/usr/bin/$prog"`.
For a program installed as a link, the shell follows that link on the
machine running the build, not inside the tree. Quickshell's own install
makes `/usr/bin/qs` a link to the absolute `/usr/bin/quickshell`. In the
build container there is no `/usr/bin/quickshell`, so the check reported
`qs (from quickshell, through quickshell) is not in the built root` and
the Build the ISO job failed on every push to main, although the image
held both files.

## Decision

`root_executable TREE PATH` (iso/root-image.sh) reads the path one part
at a time inside TREE and follows every link on the way there: an
absolute target is a path of the built root, a relative one is read from
the link's folder, a linked folder (`/bin -> usr/bin`) is followed the
same way, `..` never leaves the root, and at most 40 links are followed
in all, as the kernel allows, so any loop of files or folders ends. The
program counts when the file it reaches in TREE is an executable file.
`root_programs` uses it for every row of the table.

## Consequences

- A link whose target the built root lacks still fails, even when the
  machine building the ISO has that file: the check now answers for the
  root alone, both ways.
- tests/offline_programs_test.sh covers absolute, relative and
  folder links, a dangling link, a link only the host could satisfy, a
  file loop, folder loops (self and pair), and a relative link climbing
  past the root.
- The first run of the ISO build with this fix stopped earlier, on four
  HTTP 503s from GitHub's release downloads in `iso/fetch-fonts.sh`,
  inside curl's default seconds of retries. Each font download now
  retries any error six times, ten seconds apart, with a 20-second
  connect timeout; the pinned checksum still decides
  (tests/fetch_fonts_retry_test.sh).
