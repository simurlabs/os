# ADR 0320: i2c is a name the system uses

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0314 (an external screen's brightness over DDC/CI), ADR 0221 (the image's own users are refused as user names)
- Changes files: `crates/simurvan-install-core/src/answers.rs` (`RESERVED`), its test

## Context

Since ADR 0314 put ddcutil in the base set, the image has a group named
`i2c` (ddcutil's own, for the I2C buses). The installer still let a
person choose `i2c` as their user name, and `useradd` would make a group
of that name: the install would stop at *Create your user*, after the
disk was erased. `iso/make-image.sh` caught it and refused to build the
ISO on main (ISO E2E run 51733190174 on 3f2d6457, job 159928835656:
"user names the image uses but the installer allows (add to
answers::RESERVED): i2c").

## Decision

`i2c` joins `answers::RESERVED`; the test of refused names names it.

## Consequences

- The ISO builds again; `i2c` is refused at *Create your user* with the
  same words as every other system name.
- The image's guard stays the last word: a package that adds a user or
  group the installer allows still stops the build, never an install.

Not checked: the ISO build itself (main's next ISO E2E run is the check).
