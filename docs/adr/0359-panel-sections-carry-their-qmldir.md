# ADR 0359: a panel section carries its own qmldir; a QML error gates pull requests too

- Status: proposed (2026-12-28)
- Date: 2026-12-28
- Builds on: ADR 0352 (one folder per section), ADR 0245 and 0266 (the menu's speed, measured live in CI), ADR 0355 (simurvan's build installs qt6-shadertools), ADR 0144 and 0307 (Packages builds main only after a green CI)
- Changes: `shell/panels/*/qmldir` (new, one per panel section), `tests/menu_perf_test.sh` (`MENU_PERF_QML_ERRORS`), `.github/workflows/ci.yml` (a gated "QML errors" step after the speed step; the new test in the Shell and Quickshell jobs), `tests/package_test.sh` (SH-12's checkout carries build-packages.sh's helpers), `tests/shell_section_types_test.sh` (new)

## Context

Main's CI failed on every push from a23bbbe7 (ADR 0352) to 853422c5
(#415), so the Packages workflow, which builds main only after CI passed
on it, skipped every build and no update reached a machine. Two faults,
one hidden behind the other:

1. **A panel page lost a widget beside it.** ADR 0352 moved the Wi-Fi
   page's widgets (`WifiRow`, `BandChoice`, `SignInCard`) into
   `shell/panels/wifi/`, beside `WifiPage.qml`, found by the folder's
   implicit import. The panel builds its page from a URL
   (`Qt.resolvedUrl(<page>/<Page>Page.qml)` in `Panel.qml`), so no import
   names that folder and Quickshell, which writes a `qmldir` for every
   folder it scans from the imports, writes none for it. The page's own
   folder was then resolved with no listing, and which sibling resolved
   was chance: "SignInCard is not a type" (a23bbbe7, a090133c), "BandChoice
   is not a type" (a8897a56), "WifiRow is not a type" (853422c5), a
   different widget each process, the page never built. The same Quickshell
   behaviour was reported elsewhere with the same signature (a random sibling
   each launch), and an explicit `qmldir` in the folder cured it there.
   On a machine it is a blank Wi-Fi panel; the ISO E2E's "joining by the
   panel's keys" failed on main too, likely for the same reason (inferred,
   not proven).
2. **SH-12's checkout lacked a helper.** ADR 0355 has build-packages.sh
   fetch qt6-shadertools through `$ROOT/packaging/pacman-fetch.sh` before
   simurvan's build. SH-12 builds from a checkout of its own holding only
   build-packages.sh and the PKGBUILD, so the build stopped at the missing
   helper and SH-12 failed on #415 and every pull request after it. Main
   never reached that step: the job stopped at fault 1 first.

**Why pull requests passed.** The menu's QML error check lived inside the
live speed step, which a pull request lets fail
(`continue-on-error: github.event_name == 'pull_request'`) because a
shared runner's times are noise. An error is not a time, but it rode with
the times, so every pull request was green over it and only the push to
main held it. Fault 2 was red on #415 itself.

## Decision

1. **Every panel section ships a `qmldir`**: `module qs.panels.<name>`
   (what Quickshell would write if it scanned the folder, so an import by
   that name keeps working), then one line per type in the folder, by its
   own file, singletons marked. Every section, not only Wi-Fi: a widget
   added to any section later is one line, and the test names the missing
   one. `stage.sh` installs `shell/` whole, so the files reach the machine.
   Menu sections are imported (`qs.launcher.<name>`), Quickshell scans and
   lists them, and they are left as they are.
2. **A QML error fails a pull request.** `menu_perf_test.sh` writes what
   it saw to `MENU_PERF_QML_ERRORS`; a CI step of its own, with no
   `continue-on-error`, fails on any line, and on no file at all (the live
   run never got as far as looking). The times stay ungated on a pull
   request, as ADR 0266 decided.
3. **The failure is reproduced where pull requests run.**
   `tests/shell_section_types_test.sh` checks the files (above) in the
   Shell job, and in the Quickshell job builds every page in `Ui.pages`
   exactly as the panel does (a probe in `panels/`, the same
   `Qt.resolvedUrl`), in a headless sway (the Display page opens a
   layer-shell window, which offscreen Qt cannot), three starts: each page Ready, no
   "is not a type".
4. **SH-12's checkout carries every helper build-packages.sh runs from
   it**, read from the script (`"$ROOT/packaging/<x>.sh"`), as a real
   checkout does; a new helper cannot break it again.

## Consequences

- Main's CI can pass again, and Packages builds it.
- A new widget in a panel section must get its `qmldir` line; the test
  says which.
- Not changed: the timing checks stay ungated on pull requests; the menu
  sections keep the listing Quickshell writes.
