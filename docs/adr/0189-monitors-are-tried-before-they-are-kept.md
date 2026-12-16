# 0189. Monitors: a change is tried before it is kept

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- Asked by Saman (2026-12-16): a panel for scale and resolution, "much
  better, more reliable and more stable" than the usual monitor tools.
- Builds on ADR 0150 and audit UI-2 (`monitors apply` never touches a
  screen with a rule of the user's).

## Context

A wrong mode or scale can leave a screen black or unreadable, and the
usual fix is a config file edited blind. Hyprland takes any scale, then
blurs or rounds it when the mode is not a whole number of logical pixels.

## Decision

1. `simurvan monitors list` (Rust, `monitor_panel.rs`) gives each screen
   (`hyprctl -j monitors all`): its name and make and model, its mode,
   rate, scale and place, and every mode it offers (one per size and
   rate, largest first), each with the scales that keep it whole pixels
   (Hyprland's 1/120 steps, the same check `machine detect` uses) and
   leave at least 720 logical pixels on the short side.
2. The panel (`panels/pages/MonitorPage.qml`, SUPER+CTRL+M) draws the
   screens to scale as they are laid out, then Resolution, Refresh rate
   and Scale, each offering only what that screen can show, with the
   workspace size each scale leaves. Nothing else can be chosen.
3. Apply runs `simurvan monitors try OUTPUT --mode WxH@HZ --scale S`: it
   checks the choice against the screen's own list, writes what the
   screen had (`$XDG_RUNTIME_DIR/simurvan/monitor-trial.json`), starts
   `simurvan monitors revert --trial ID --after 15` in its own session
   (`setsid -f`), and only then applies the change. If the revert cannot
   be started, nothing changes.
4. Unless Keep (Enter) comes within 15 s, the screen goes back by itself:
   a closed panel, a crashed shell or a black screen do not stop it. Go
   back (Esc) puts it back at once. A revert left by an earlier trial
   finds another id and does nothing.
5. Keep (`simurvan monitors keep`) writes the rule into the panel's own
   block of `~/.config/simurvan/monitors.lua` (between `-- simurvan:
   Monitors panel ... begin` and `end`), one line per screen, replacing
   that screen's line; every other line of the file stays as it was. The
   screen is then the user's: `monitors apply` leaves it alone.
6. A connector name goes into Lua only when it is letters, digits, `-`
   and `_`.

## Consequences

- Nobody edits a file to change a screen, and no change can strand one.
- Position stays where the screen was; arranging screens is not part of
  this panel yet.
- Tests (`monitor_panel::tests`, each fails without the module): modes
  parsed, deduplicated and ordered; only whole-pixel scales offered;
  a choice the screen cannot show refused; the rule one line Hyprland
  reads; unsafe names refused; keep touches only the panel's block; a
  kept trial is never reverted and an old revert leaves a new trial.
