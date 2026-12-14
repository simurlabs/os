# 0152. The ISO's own packages are trusted through the medium

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Amends: none. Records why audit IC-18's suggested fix is not taken.
  Builds on [0025](0025-trusted-medium-and-hardware-report.md) and
  [0146](0146-the-medium-check-is-an-integrity-check-and-names-the-release-key.md)
  (the medium's signed manifest), [0144](0144-the-signing-keys-never-reach-build-code.md)
  (no signing key in build code), [0045](0045-driver-cache-on-the-iso.md)
  (the driver cache).
- Audit IC-18 (info): "Packages from the ISO are installed without their
  signatures ... Fix: copy the `.sig` next to each package and run with a
  temporary conf `LocalFileSigLevel = Required`, as `from_cache` does."

## Context

Step 9 of the install (`steps.rs`, `iso_pkg`) installs seven package files
from `/usr/local/share/simurvan/pkgs` in the live system with `pacman -U`:
`simurvan`, `simurvan-keyring`, `simurvan-snapshot`, and Simurvan's own
builds of `quickshell`, `hyprland`, `plymouth` and `greetd`.

Where those files come from (`iso/build.sh`):

- `simurvan`, `simurvan-keyring` and `simurvan-snapshot` are built by the
  ISO job itself, from the commit being built (`packaging/build-packages.sh`).
- `quickshell`, `hyprland`, `plymouth` and `greetd` are the published files
  when their version is in the repository, and then `iso/build.sh` checks
  each `.sig` against the repository key before using it; otherwise they
  are built by the ISO job too.

A file the ISO job builds has no signature: ADR 0144 keeps every signing
key out of build code, and the ISO job is build code. Signing them would
mean giving the ISO build a repository key, which is exactly what 0144
forbids. The driver cache (ADR 0045) can require signatures because every
file in it is Arch's own, signed by its packager.

What protects the seven files instead: they are inside `airootfs.sfs`,
whose SHA-256 is in the medium's manifest (`simurvan/medium.sha256`),
signed by the release subkey on a tag (ADR 0146) and checked by the live
system before the installer runs. The installer binary that runs step 9 is
in the same image. A change to the package files after the build is a
change to that image, which the check refuses; an attacker who can change
the image after the check can change the installer as well, so a second
signature on the packages, checked by that installer, would add no
protection against that attacker.

## Decision

1. The ISO's own packages keep being installed without per-file
   signatures; `iso_pkg` keeps leaving `.sig` files out. Their trust is
   the medium's manifest (ADR 0025, 0146), the same as the installer's.
2. No signing key is added to the ISO build for this (ADR 0144 stands).
3. The installed system's later updates of these packages come from the
   signed repository (`SigLevel = Required`), so the unsigned copy is
   replaced by a signed one at the first update of each.
4. `iso_pkg` names this ADR beside its `.sig` filter, so a later reader
   does not take the filter for an oversight.

## Consequences

- IC-18 is closed as "by design, documented", not as fixed.
- With `simurvan.medium_check=off` (ADR 0025) nothing checks the image,
  the installer or these packages; that switch already says the medium is
  not checked.
- If the ISO is ever built only from published, signed packages (no build
  in the ISO job), requiring their signatures as the driver cache does
  becomes possible and should be revisited.
