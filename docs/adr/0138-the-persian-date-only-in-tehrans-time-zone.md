# 0138. The island shows the Persian date only in Tehran's time zone

- Status: accepted (2026-12-13, Saman)
- Date: 2026-12-13
- Audit fix UI-7 (low). Builds on [0078](0078-persian-only-where-the-machine-is-set-up-in-iran.md) (Persian only where the machine is set up in Iran) and [0028](0028-one-home-for-simurvan-files.md) (the bar's layers).
- Does not edit 0078 or 0028 in place.

## Context

The bar's system layer (`shell/settings/bar.json`) set `"date": "jalali"`,
so every machine's island showed the Persian (Solar Hijri) date in
Persian script, mirrored, whatever its region. ADR 0078 keeps Persian to
machines set up in Iran (`Asia/Tehran`) for the keyboard; the date did
not follow it, and a reader of any other region saw a line they could
not read. The rest of the interface is English.

## Decision

1. **The system layer's date is Gregorian**: `"date": "gregorian"`, in
   English whatever the system's locale (`ddd d MMM`, as `Sun 13 Dec`),
   in the interface's font, not mirrored. `"none"` still hides it.
2. **The machine layer asks for the Persian date only in `Asia/Tehran`**:
   `simurvan machine detect`, which runs at every boot, writes
   `/etc/simurvan/bar.json` with `"date": "jalali"` when `/etc/localtime`
   names exactly `Asia/Tehran` (the zone ADR 0078 reads), and
   `"gregorian"` otherwise or when the zone cannot be read. It follows a
   changed time zone at the next boot.
3. **The admin's and the person's choice win**: a `/etc/simurvan/bar.json`
   without detect's first words is the admin's and is never written, and
   `~/.config/simurvan/bar.json` is read on top of both (ADR 0028).
4. **No translation framework**: the interface stays English (a fixed
   product decision); only the date changes with the zone.

## Consequences

- A new install outside Iran shows an English date; one in Tehran's zone
  shows the Persian date as before, from the first boot.
- `simurvan doctor` names the file `bar (detected)`; an empty one is
  reported as the other detected files are.
- The file is the boot's, not the installer's: the installer writes no
  bar.json, and the zone it sets is read at the first boot.
- Tests: `machine::tests::the_persian_date_is_only_for_a_machine_in_tehrans_time_zone`,
  `layers::tests::every_layer_is_reported` (doctor).
- Not proved in a session: the island drawing the English date
  (Quickshell's `toLocaleDateString` with `en_US`).
