# ADR 0389: No descriptions: each screen says only what the person came for

- Status: proposed
- Date: 2026-12-31
- Rule from Saman (2026-12-31): no description lines or extra detail anywhere in the interface, now or later; give the person the one thing they expect, so the whole system reads at a glance.

## Decision

1. **A row is its mark, its name and its value or button.** No line under
   it that explains what an option does. Removed: Bar's "12 hours, AM and
   PM"; Keyboard's "when a key is held" and "before it repeats"; Layouts'
   "centred"; Pointer's "content follows your fingers / the wheel";
   Firmware's "asks the LVFS".
2. **Install: an app is a mark, a name and a button.** Its description is
   gone from the catalog (`about` removed from `apps.json` and `App`), and
   the confirm sheet asks the question and gives the size only: Download
   and On disk to install, Frees to remove. No repository, version,
   package count or package names.
3. **A state or a problem is the fact alone.** "Offline", "Search failed",
   "Nothing else found", "Package list not downloaded yet", "Needs 32-bit
   packages", "No match", "No networks", "No screen found", "On mains
   power", "None yet", "Hours as 22:00", "Memory only", "Shift+Delete
   again to clear", "Offline. Nothing changed.", "Set in apps.lua",
   "Mixed", "<app> not installed". Hints on what to try next and how a
   feature works underneath are removed (the launcher's "Try fewer
   letters...", Appearance's "Make your own: simurvan theme new", Wi-Fi's
   "The system asks one fixed address every few minutes", the 32-bit
   drivers line on Games).
4. **Kept, because they are the thing itself:** live values and states
   (battery "Paused until the power changes", a screen "Off while the lid
   is closed", dates, times, app names in Sound), consent and safety words
   (firmware's consent, "cannot be undone"), the licence line in About,
   and every `Accessible.description` (what a screen reader says is not
   shown on screen).
5. **From now on** a new screen or row adds no description line; review
   holds new work to this ADR.

## Consequences

Fewer words on every page; search in Install matches an app's name, id and
packages (not a description).
