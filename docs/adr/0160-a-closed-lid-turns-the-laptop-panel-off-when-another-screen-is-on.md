# 0160. A closed lid turns the laptop's panel off when another screen is on

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Supersedes: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 6 (which screen the bird, the field and the keyboard are on), only on a machine with a laptop panel and another screen on; every other case of decision 6 stands
- Builds on: [0028](0028-one-home-for-simurvan-files.md) (the layers that give a screen its rule), [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) (the desktop's cover on the login screen's screen), [0150](0150-a-neighbour-stays-beside-a-rescaled-screen.md) (`monitors apply`)
- Fixes audit RX-UI-6. Does not edit 0072.

## Context

Nothing in Simurvan handled the lid. logind leaves a docked laptop's lid
alone (`HandleLidSwitchDocked=ignore`, logind.conf(5)): with an external
screen connected and the lid closed, the laptop's own panel stayed on in
Hyprland, under the lid, with windows and the shell on it.

The login screen drew the Simurgh, the field and the keyboard's focus on
the screen at the top left of the layout (ADR 0072 decision 6). With
`position = "auto"` the first screen Hyprland adds sits at 0,0, and that is
usually the laptop's panel (eDP): a person with the lid closed saw only
the night on the external screen, the field out of sight under the lid.
The desktop's cover (ADR 0074) chose its screen the same way.

## Decision

1. **The panel is off under a closed lid while another screen is on.**
   `hypr/lid.lua`, used by the desktop (`hypr/simurvan.lua`, after the
   layers) and by the login screen's Hyprland (`greeter/hyprland.lua`),
   turns every laptop panel off (`hl.monitor({ output = ..., disabled =
   true })`) when the lid is closed and a screen that is not a laptop
   panel is on. A laptop panel is a connector starting with `eDP`, `LVDS`
   or `DSI`, as `simurvan`'s `is_internal` (crates/simurvan-cli/src/
   machine.rs) and `shell/greeter/Screens.js` name them.
2. **Never no screen.** With no other screen on, a closed lid changes
   nothing (logind suspends an undocked laptop, as before). A panel this
   turned off comes back when the lid opens or when the other screens go
   (unplugged, or turned off).
3. **Back by reading the config again.** A panel comes back with
   `hyprctl reload`, so it has every rule the layers give it (the
   machine's scale, the person's own line), and `simurvan monitors apply`
   runs after that read as after any other (ADR 0150). Only a panel this
   turned off since the config was last read is brought back: one the
   config itself keeps off is never touched, so there is no loop of reads.
   `monitors apply` reads only the screens that are on, so it never turns
   a panel on or moves it.
4. **What the lid is.** The `Lid Switch` device's `switch:on` and
   `switch:off` binds (on the lock screen too, `locked = true`); and
   logind's `LidClosed`, asked by `bin/lid-state` (`busctl`, at most 5 s)
   when Hyprland starts (the lid may be closed already), at every config
   read, and whenever a screen comes or goes, given back as `hyprctl eval
   'simurvan_lid(true|false)'`. A logind that does not answer changes
   nothing.
5. **The login screen prefers another screen than the panel.** The Simurgh,
   the field and the keyboard are on a screen that is not a laptop panel
   when one is on, then on the one at the top left of the layout
   (`Screens.primary`); the desktop's cover follows the same choice, so the
   picture carries on on the same screen. With the lid closed the panel is
   off and so not listed at all.
6. **Kept on by choice.** `simurvan.monitors.lid = false` in
   `~/.config/simurvan/monitors.lua` leaves the panel on with the lid
   closed. The login screen has no person's layer and always follows 1.

## Consequences

- A docked laptop with the lid closed shows the login screen, the desktop
  and its windows on the external screen; opening the lid brings the panel
  back where the config puts it.
- Opening the lid reads the config again: the same as saving a config
  file (rules `hyprctl eval` added, such as `monitors apply`'s, are sent
  again by `monitors apply` after the read).
- A laptop with the lid open and an external screen shows the login screen
  on the external screen, not the panel (decision 5).
- A switch named other than `Lid Switch` (some boards) is seen only through
  logind, when a screen comes or goes or the config is read.

## Not in this decision

- logind's own lid settings (`HandleLidSwitch*`): unchanged.
- Turning the panel off with the lid open (`dpms`), or mirroring.

## Test

- `tests/lid_test.sh`: `hypr/lid.lua` under Lua 5.4 with a stand-in
  Hyprland (closed with another screen on, closed alone, opened, the other
  screen unplugged under a closed lid, the lid closed at start, a config
  read with the lid closed and after it opened, a desktop with no panel,
  `simurvan.monitors.lid = false`), `bin/lid-state` with stand-ins for
  busctl and hyprctl, and the wiring.
- `tests/shell_logic_test.sh`: `Screens.js` (panels by connector; the
  other screen first, then the top left).
- `tests/greeter_test.sh`: the login screen and the cover both take
  `Screens.primary`.
- `tests/hypr_lua_check.py`: the desktop and the login screen's files
  against the Hyprland 0.57.2 API (a chord bound twice is counted per
  compositor: both bind the lid's switch).
- Not run here: a real lid, or the ISO E2E (QEMU has no lid switch).
