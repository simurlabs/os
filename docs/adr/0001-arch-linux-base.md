# 0001. Arch Linux as the base

- Status: accepted
- Date: 2026-11-27

## Context
We need a base with current Hyprland, Quickshell and Qt, a simple packaging
format we can host ourselves, and an audience that already runs keyboard-first
Wayland desktops. An RPM-based distribution was considered: more conservative,
atomic variants available, but Hyprland is only available through COPR there.

## Decision
Build on plain Arch Linux.

## Consequences
- Newest upstream versions land quickly; we absorb the breakage risk with our
  own repo (ADR 0004) and snapshots (ADR 0006).
- Only plain Arch is supported by the installer; derivatives get a warning
  from `simurvan doctor` and are refused by the installer.
