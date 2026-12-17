# ADR 0221: Firmware updates on every machine, silent on the network until asked

- Status: proposed (2026-12-17)
- Builds on: ADR 0068 decision 5 (fwupd installed, and silent on the network
  until the person says yes), ADR 0218 (the Update and System groups of the
  Simurvan menu), ADR 0006 (a snapshot before every change to the system)

## Context

ADR 0068 decision 5 put fwupd in the base set and kept it off the network
until the person agrees, and left the exact keys to the pull request that
builds it. Saman (2026-12-17) asked that it really work, on every
hardware: on every machine the feature works and says the truth. Machines
differ in exactly the ways that stop a firmware update: some start in
legacy BIOS mode, some have no EFI system partition mounted, some are on
battery, some have Secure Boot on, some have no device fwupd can update
(most virtual machines), some are Arm computers without UEFI, and fwupd or
its daemon can be missing. None of these may be silent or a crash.

The keys below were read from the packages in the dated snapshot of
2026-11-29: `fwupd` 2.1.10-1 and `passim` 0.1.13-1 (their `fwupd.conf(5)`,
`/etc/fwupd/remotes.d/lvfs.conf`, `/etc/passim.conf` and systemd units).
fwupd depends on passim, so passim is always installed with it; passim has
no `[Install]` section and starts only through D-Bus activation
(`SystemdService=passim.service`).

## Decision

1. **fwupd in the base set, silent until asked.** `fwupd` is in
   `installer/packages/base.txt`. Both installs (`steps.rs` and
   `install.sh`) copy two files Simurvan ships in
   `/usr/share/simurvan/fwupd/` into place and mask two units:
   - `/etc/fwupd/fwupd.conf` (mode 0640, as fwupd ships it):
     `P2pPolicy=nothing` (publish neither metadata nor firmware to other
     machines) and `OnlyTrusted=true` (fwupd's default, held so a change
     is seen).
   - `/etc/fwupd/remotes.d/lvfs.conf`: fwupd's own LVFS remote with
     `Enabled=false`, `AutomaticReports=false`,
     `AutomaticSecurityReports=false`, and no `ReportURI`: fwupd has
     nowhere to send a report, so none is ever sent, before or after
     consent.
   - `systemctl mask fwupd-refresh.timer passim.service`: no metadata
     refresh on a timer, and passim cannot be started, even by D-Bus.
   Both files are `backup` files of the fwupd package: pacman keeps them
   on an fwupd update and puts a new version beside them as `.pacnew`.
   A test (`tests/firmware_test.sh`, and the system crate's unit tests)
   holds every key and the install lines.
2. **Reading works from the start, with no network.**
   `simurvan firmware status` (JSON, for the shell) and
   `simurvan firmware devices` (for a person) list each device fwupd reads
   (`fwupdmgr get-devices --json`), its firmware version, and what it can
   do: an update offered, up to date, not checked yet, off, or why it
   cannot be updated. Updates are read from the metadata fwupd already has
   (`get-updates --no-metadata-check`), only after consent.
3. **Every reason is said.** In plain words, with fwupd's own words after
   them when they come from fwupd: fwupd not installed; its daemon not
   answering (with the first line of what it said); started in legacy BIOS
   mode (the computer's own firmware cannot be updated, a drive's or a
   receiver's still can); an Arm computer that did not start through UEFI;
   no EFI system partition mounted at `/boot`, `/efi` or `/boot/efi`;
   Secure Boot on (read from its EFI variable; fwupd decides, and says so
   on the device); on battery, with its charge; each of fwupd's device
   problems (`require-ac-power`, `lid-is-closed`, `system-power-too-low`
   and the rest); a device whose maker offers no updates through fwupd;
   and a machine where no device can be updated at all.
4. **Consent, asked once, in words.** The Firmware panel and
   `simurvan firmware consent` say what is sent (this computer's internet
   address and the name of each update it downloads, which says what
   kind of device it is, to the LVFS), what comes back (the makers' signed
   list of firmware), and that it can be turned off again.
   `pkexec simurvan firmware consent on` keeps `yes` in
   `/etc/simurvan/firmware-consent`, turns the LVFS remote on, and unmasks
   and enables `fwupd-refresh.timer` (fwupd's own check, which downloads
   the list at most about once a day); `off` turns the remote off, keeps
   `no`, and disables and masks the timer. passim stays masked and
   `P2pPolicy=nothing` either way. `simurvan firmware refresh` asks the
   LVFS now, and refuses without consent.
5. **An update is the person's, after a snapshot.**
   `simurvan firmware update DEVICE` says what it would apply and what
   cannot be undone, and changes nothing; with `--yes` (as root; the shell
   uses pkexec) it checks again that the update is offered and nothing
   holds it back (no consent, a device problem, on battery, no EFI system
   partition, legacy BIOS for the computer's own firmware), takes a
   snapper pre snapshot like every system change, runs `fwupdmgr update`
   with `--json` (no question, no report) and `--no-reboot-check` (never a
   restart by itself), then the post snapshot. Firmware already written
   cannot be undone by a snapshot or Earlier systems; that is said before.
   Only a device id as fwupd makes them (40 hex digits) reaches fwupdmgr.
6. **In the menu.** A Firmware entry in the Update group, after Earlier
   systems, opens the Firmware panel (SUPER+CTRL+F): the answer first, the
   consent words and the button when off, Check for updates and Turn off
   when on, the machine's reasons, then each device with its version and
   why. An update asks once more and says what cannot be undone.
7. **Doctor.** `simurvan doctor` has a `firmware` line: off, with how to
   turn it on (not a warning); on; a warning when fwupd is missing or when
   `fwupd-refresh.timer` is enabled though the person never said yes.

## Consequences

- The feature is proven by unit tests on fwupd-shaped JSON (a laptop with
  a UEFI capsule update, a desktop with none, a legacy BIOS machine, a
  virtual machine with nothing, no EFI system partition with Secure Boot
  on and on battery, the daemon absent, fwupd absent) and by the file
  test. It is not proven on real hardware: whether a given machine's
  firmware is on the LVFS is its maker's, and the capsule is written by
  the machine's firmware at the next start, which no test here sees.
- A machine installed before this change gets fwupd, its settings and the
  masks only from a new install; `simurvan update` does not add base
  packages. Doctor says fwupd is missing there.
- fwupd and its dependencies (passim, avahi, libqmi, libmbim, tpm2-tss,
  udisks2, fwupd-efi) make the ISO larger; the ISO size check of ADR 0045
  decides on CI.
- Secure Boot: Simurvan machines run with it off until the machine-local
  key exists (ADR 0068 decision 6); with it on, fwupd's start-up helper
  is not signed for the machine, and fwupd says so on the device.
