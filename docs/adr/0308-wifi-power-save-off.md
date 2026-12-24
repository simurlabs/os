# ADR 0308: Wi-Fi power save is off unless a connection asks for it

- Status: proposed (2026-12-24)
- Date: 2026-12-24
- Builds on: ADR 0042 (the hardware table: only what we can justify), ADR 0261 (automatic power profiles)
- Changes files: `system/usr/lib/NetworkManager/conf.d/50-simurvan-wifi-power-save.conf` (new), `iso/profile/airootfs/etc/iwd/main.conf` (new); test `tests/wifi_power_save_test.sh` (in CI, the Arch job)

## Context

Nobody in Simurvan chose Wi-Fi power save, yet it is on for every radio.
The chain, read from the sources:

1. Arch's kernel is built with `CONFIG_CFG80211_DEFAULT_PS=y`
   (`config.x86_64` in Arch's `linux` package): mac80211 turns power save
   on for every radio that supports it.
2. NetworkManager, told nothing, leaves it alone. In
   `src/core/devices/wifi/nm-device-wifi.c` (`set_powersave`) a connection
   at `802-11-wireless.powersave = 0` (default) takes the global
   `wifi.powersave`, and with no global value falls back to `1` (ignore):
   it never calls `nm_platform_wifi_set_powersave`.
3. Simurvan sets neither. The live system's iwd has no setting either.

On several radios power save costs far more than it saves:

- Intel Wi-Fi 7 (BE200, BE201, BE211; `iwlmld`): queue stalls, firmware
  NMIs and soft lockups that freeze the whole machine for 10 to 35 s
  (a public bug report on a BE201, kernel 6.19; a BE200 write-up on Meteor Lake whose
  working setup includes `power_save=0`); a public report on a BE211
  counted 3 hard freezes in 2 h 50 min with power save on and none in
  7 h 52 min with it off, nothing else changed.
- Qualcomm QCC2072 (`ath12k`): transmit stalls silently while receive
  stays up, after 45 to 120 min on a Wi-Fi 7 link, with power save on.
- Older Intel radios: silent packet loss with power save on (Arch forum,
  an 8260), and 20 to 300 ms wake-up delays on an idle link in general.

What it saves is small: measured on radios where it works, 0.07 W to
0.5 W at idle, a few minutes to about twenty over a full discharge. A
freeze loses the person's work.

## Decision

Off, everywhere, by the network stack's own setting; no script, no rule
that toggles it, no list of cards that must be kept current.

1. **Installed system.** NetworkManager's vendor directory gets
   `50-simurvan-wifi-power-save.conf`: `[connection] wifi.powersave = 2`
   (off). Every connection left at default takes it when it comes up.
   It is the vendor layer (`/usr/lib/NetworkManager/conf.d`), so a file
   in `/etc/NetworkManager/conf.d` overrides it, and a connection that
   sets its own `powersave` (3, on) keeps it: power save stays one
   command away for whoever wants it on a radio they trust.
2. **Live system.** iwd's `[DriverQuirks] PowerSaveDisable=*`, so the
   installer's Wi-Fi does not freeze on the same radios.

Not done: a battery-only allowlist of radios with power save on. It
would need our own measurements on each radio (idle watts after the link
settles, idle-link latency, hours awake on battery without a stall), a
service toggling it on every plug and unplug, and a list that is wrong
the day a firmware regresses (the BE211 above was judged safe in short
tests and froze only after 15 to 90 minutes awake). If measurements on real
machines show a radio worth it, it goes in the hardware table (ADR 0042)
with that evidence, and this ADR is revisited.

## Consequences

- No Wi-Fi freeze, stall or idle-link delay from power save, on any
  radio, from the installer on.
- A laptop on battery with a radio where power save works spends up to
  about 0.5 W more at idle while connected.
- Nothing changes for a connection someone already set to on, or for a
  machine with its own `/etc/NetworkManager/conf.d` value.

## Tests

`tests/wifi_power_save_test.sh` (CI: Arch job, with `networkmanager`):
NetworkManager's own parser (`NetworkManager --print-config` with only
our vendor file) reads `wifi.powersave=2` from it, and a file in
`/etc/NetworkManager/conf.d` still overrides it; `packaging/stage.sh`
ships `system/` to the same path; iwd's `main.conf` on the live system
disables power save for every driver (`PowerSaveDisable=*`), and
`iso/build.sh` copies the profile over the base. It fails before this
change (no file, NetworkManager reads no value).
