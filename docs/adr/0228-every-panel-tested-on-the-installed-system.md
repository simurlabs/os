# ADR 0228: Every panel of the desktop shell is tested at work on the installed system

- Status: proposed (2026-12-17)
- Builds on: ADR 0036 (the installed system's end-to-end test, its screens judged by their pixels), ADR 0037 (two chains of boots over one install), ADR 0188 (the shell's IPC, the keys through it), ADR 0196 (actions.json: every key in one list), ADR 0211-0227 (the panels redesigned)
- Changes: nothing decided before; boot 1 of the canary chain does more

## Context

Every panel was redesigned in ADR 0211-0227 and checked by unit tests of its
pure parts and by previews against stand-in services. None of that proves a
panel works on a machine: that its key opens it in the real Hyprland session,
that its keys reach the real daemons, that the command its service runs does
what the panel says. The ISO end-to-end job already installs Simurvan in a
UEFI VM, logs in through the login screen and drives the desktop by its keys
(QEMU key presses, `E2E-KEYS`), but it opened no panel. Saman (2026-12-17):
"test them all, the OS must never break".

## Decision

1. **Where.** `tests/e2e/panels-guest.sh`, sourced by `iso-guest.sh`, runs
   on boot 1 of the canary chain in the job "Install from the ISO and test
   the installed system (x86_64 UEFI VM)", after the desktop's own keys, in
   saman's real session with the real shell. Everything it makes is undone
   before the boot goes on (radios, sinks, battery, player, keyboard, time
   zone, do not disturb).
2. **Every page.** The pages are the installed shell's own list
   (`Ui.pages`); a page with no run in the script is a failure, at run time
   and in `tests/panels_e2e_test.sh`. Each page is opened by its key from
   `actions.json` (the runner types Super+Ctrl+letter; `qmp_shots.py` learns
   `{super-ctrl-…}` and `{del}`), its page read back from the shell with a
   new IPC call, `qs ipc call shell page`, its screen kept
   (`shots/panel-NAME.png` in the job's screens) and closed with Escape. The
   Keys panel's SUPER+/ is Shift+7 on the German keyboard this VM installs,
   which the runner cannot type as that bind: it is opened by the very
   command its key runs (`qs ipc call shell toggle keys`).
3. **Real devices where the kernel has them**, made in the VM and driven
   through the daemons a real one goes through:
   - Wi-Fi: two `mac80211_hwsim` radios; the second is not NetworkManager's
     and is an access point (wpa_supplicant in AP mode, systemd-networkd's
     DHCP server on that link only); the first is NetworkManager's, as a
     laptop's. In the panel: 1 picks the network, its password typed, Enter
     joins (connected, an address from the DHCP server); 1 then Delete twice
     forgets it. By the service's commands: the list, a wrong password
     refused with the words the panel shows and nothing saved, the right one
     joins, disconnect, a saved network joins with no password, the radio
     off and on (it joins by itself), forget; the bar's status and
     `simurvan net link` read it.
   - Sound: PipeWire null sinks and a null source. In the panel: 4 sets the
     output to 40%, M mutes and unmutes, Right adds 5%. The output switched
     to the other sink, and the hardware keys' own `wpctl` commands
     (keys.lua) on the output and the microphone.
   - Battery: the kernel's `test_power`: 60% discharging, 70% charging, 12%
     low (the status' `low`, UPower's warning level), full; the panel's
     screen at 12%.
   - Media: `tests/e2e/mpris_player.py`, a player on the session bus (GIO
     through ctypes, as `portal_chooser.py`) that logs each MPRIS call. In
     the panel: Space pauses, Right is the next track, Up raises the
     volume, 5 jumps to half the track; the hardware key's `playerctl
     play-pause` and a seek.
   - Notifications: `notify-send` to the shell's daemon: a card rises and
     the centre keeps it; M in the centre mutes the app (kept in
     `notifications.json`), its next notification shows no card, M unmutes;
     do not disturb on (`simurvan dnd on`) holds the cards, then off.
   - Display: the VM's screen as `simurvan monitors list` reads it, the same
     as Hyprland's; a change tried (`simurvan monitors try`, another scale or
     mode), put back by `revert`, and a trial nobody keeps put back by itself.
   - Keyboard (last, since the runner types with it): Persian added with
     `simurvan keyboard set`, used from the bar's panel by Right and Enter
     (`hyprctl switchxkblayout`), `next`, the order, the switch key, repeat,
     removed; the setting, `input.lua` and the layout put back as they were.
   - Time, About, Updates, Firmware, Project: each panel's command answers
     (the time zone changed and put back as root: from the session it asks
     polkit, whose agent would open a dialog). Keys: every key `actions.json`
     lists is bound in Hyprland (`hyprctl -j binds`). Power: never pressed;
     logind says the session may power off and reboot, and the session is up
     after the panel closed. Calendar: opened, shown, closed.
   - Bluetooth: the installed packages carry no controller emulator for
     `hci_vhci`, so there is no adapter: the kernel makes no
     `/sys/class/bluetooth`, bluetooth.service does not start (its
     `ConditionPathIsDirectory`), so BlueZ is not on the bus and the panel
     says "No Bluetooth adapter found."; the restart says the same at once,
     without asking `bluetoothctl`, which would wait for BlueZ for ever.
     Power, scan, pairing and connecting are **not** proven by this job.
4. **As the shell runs them.** Commands that ask polkit (NetworkManager,
   logind) run inside the session: written to a script and started by
   Hyprland (`hyprctl dispatch "hl.dsp.exec_cmd(…)"`), as the shell and the
   keys start theirs; root never stands in for the person there.
5. **Lines.** `E2E: PANELS: system up …` once the login is through and the
   shell answers; `E2E: PASS|FAIL panel NAME: …` for each check; `E2E: PANEL
   NAME: PASS n/n` or `FAIL k/n <first reason>` when a panel is done;
   `E2E: PANELS: k of 16 panels passed (… checks), in S s`. The runner shows
   the PANELS and PANEL lines in the job's log while the VM runs, prints
   them again at the end, and fails the job when a panel failed or the total
   line is missing. A failed check is also a FAIL of the boot (the chain
   fails).
6. **No new package.** Everything used is on every machine already:
   `mac80211_hwsim`, `test_power` and `hci_vhci` are modules of the kernel
   package; wpa_supplicant comes with NetworkManager; systemd-networkd,
   busctl and timedatectl with systemd; pw-cli, pw-dump and wpctl with
   PipeWire and WirePlumber; playerctl, notify-send (libnotify), upower,
   jq and python are in the base set. Nothing is added to `base.txt` or
   `BASE_TOOLS`, and the aarch64 lock is untouched.
7. **Drift caught without a VM.** `tests/panels_e2e_test.sh` (CI's e2e
   tests job) checks that every page has its run, key and PANEL line, that
   every check calls what the service calls (the same subcommands and
   options, the same keys the page answers to, keys.lua's commands, the
   files and layers), the wiring into boot 1 and the runner, the lines'
   form, and runs the media player on a private bus where the runner has
   dbus-run-session and gdbus.

## Consequences

- Boot 1 takes longer: about 3 to 4 minutes more, estimated (the slowest
  parts are the wrong Wi-Fi password, up to a minute, and the 36 s the shell
  takes to read do not disturb), well inside its 900 s limit and the job's
  50 minutes; not measured yet, since only CI runs the VM.
- The job can now fail for something in the VM's devices rather than the
  shell: a kernel without one of the modules, wpa_supplicant without AP
  mode, NetworkManager slow to join, UPower's warning thresholds. Each
  failure names its check and keeps its screen.
- Bluetooth beyond "no adapter" and the Power panel's actions stay untested
  here; Keys' SUPER+/ is opened by its command, not typed.
- The shell gains one IPC call, `page`, that only reads.
