# 0036. Clients draw in software where the GPU cannot be shown; watchdogs for a screen that shows nothing

- Status: accepted
- Date: 2026-12-03

## Context

On VMware Workstation, Saman's install of Simurvan (from 5a34ea9, which had
no VMware handling at all) came up with a black login screen and a cursor:
no greeter, and after a blind login no bar, and Nautilus did not open.

Upstream reports from other Hyprland users on VMware describe the same
screen (aquamarine #360, Hyprland #16175, both closed "not planned"):
VMware's DRM driver, vmwgfx, hands out buffer handles that Hyprland's
dmabuf import cannot use, so every client that draws with the GPU and
hands Hyprland a dmabuf is refused or killed on `wl_surface.attach`.
`LIBGL_ALWAYS_SOFTWARE=1` on the *clients* avoids it; given to Hyprland
itself, aquamarine has no renderer left and nothing starts.

What Simurvan had on main (since #93), never run on VMware from an ISO and
never in CI:

- `bin/greeter` and `bin/session` exported `QT_QUICK_BACKEND=software` and
  `GSK_RENDERER=cairo` *before* Hyprland, so Hyprland and every child had
  them; there was no `LIBGL_ALWAYS_SOFTWARE`, so Qt's and GTK's EGL could
  still hand Hyprland GPU buffers (unverified either way).
- The machine layer put the same two variables in `/etc/simurvan/env.lua`,
  which is Hyprland's own environment.
- Nothing gave them to systemd's user manager or to D-Bus activation, which
  start Nautilus (`org.freedesktop.FileManager1`) and the portals.
- The greeter fell back to the text login only when Hyprland or `qs`
  *exited*. A greeter that runs and shows nothing, which is exactly the
  VMware screen, kept the person out for good. The same held for the shell
  after a login.
- The greeter's output went to a file under its runtime directory, and its
  `HOME` was `/`.

## Decision

1. **A client environment, separate from Hyprland's.** `simurvan machine
   detect` writes `/etc/simurvan/client.env` (machine layer, same marker
   rule as its other files): `KEY=value` lines for Hyprland's clients. On
   vmwgfx it is `LIBGL_ALWAYS_SOFTWARE=1`, `QT_QUICK_BACKEND=software`,
   `GSK_RENDERER=cairo`; otherwise nothing. `env.lua` keeps only what is
   Hyprland's own (no hardware cursor on vmwgfx) and never names these
   variables; a unit test and the Lua config check hold that.

2. **One way in: `/usr/share/simurvan/bin/client-env`.** It runs a command
   with `client.env`, plus the same software set when
   `SIMURVAN_CLIENT_SOFTWARE=1` (a start forced into software rendering,
   decision 4). It is put in front of every client Simurvan starts: the
   greeter's `qs`, the shell, mako, and the apps the keys open
   (`simurvan.client` in the Lua config, which a person's own keys can use
   too). Hyprland itself is never started through it: the greeter and the
   session only export `SIMURVAN_CLIENT_SOFTWARE`, which nothing but
   `client-env` reads.

3. **Pushed at session start.** `bin/session` runs `client-env --push`
   before Hyprland starts: `systemctl --user import-environment` and
   `dbus-update-activation-environment` with the set, so Nautilus, the
   portals and any other service started through systemd or D-Bus draw the
   same way. Hyprland's own environment stays clean.

4. **The login screen's watchdog.** `bin/greeter` starts Hyprland in the
   background and asks it (`hyprctl -j layers` and `clients`, with the
   instance `greeter/hyprland.lua` writes down) for the greeter's layer,
   namespace `simurvan-greeter`. If it is not on the screen within 20 s,
   Hyprland is stopped, the journal says "the graphical login drew nothing
   (GPU: …)", and the text login (`agreety`) takes tty1. The GPU is named
   as one line, driver and PCI ids (`vmwgfx 0x15ad:0x0405`), from sysfs
   (`client-env --gpu`).
   - The next start tries once more with the client software set forced.
     When that draws, it is kept in `/var/lib/simurvan/greeter/software`
     for that GPU line; the desktop session reads it too. When the GPU
     line changes (a new GPU, the disk in another machine), the memory is
     dropped and the GPU is tried again.
   - When the forced start draws nothing either, software stays kept (it
     is the safer try) and every start still ends at the text login after
     20 s. There is no permanent text-only mode: an update may fix the
     cause.
   - A greeter that ends cleanly without ever being on the screen also
     ends at the text login (no loop of blank starts).
   - The directory is made by greetd's drop-in (`ExecStartPre`), owned by
     the user `greeter`, only where greetd runs.

5. **The shell's watchdog.** `bin/shell-watch` starts with the desktop.
   When the rail and island layers (`simurvan-rail`, `simurvan-island`) are
   not on the screen after 30 s, it says so in the journal (naming the
   GPU), stops that `qs`, pushes the software set, starts the shell again
   through `client-env` with it, and sends a notification naming the GPU.
   It records the outcome in `~/.local/state/simurvan/shell-drew-nothing`;
   when software drew, the next sessions on that GPU start in software.
   It restarts once only.

6. **Everything in the journal.** The greeter's own lines
   (`simurvan-greeter`), its Hyprland (`simurvan-greeter-hyprland`) and its
   `qs` (`simurvan-greeter-qs`, Wayland protocol errors included, which
   libwayland prints to stderr) go to the journal through `systemd-cat`;
   so do the shell watchdog (`simurvan-shell-watch`) and a restarted shell
   (`simurvan-shell`). Each watchdog also logs, at info, how many seconds
   the screen took to show.

7. **`simurvan doctor` reports it** in a new `graphics` check: apps drawing
   in software from the machine layer (pass), and anything a watchdog
   found (warning, with what clears it).

8. **The greeter gets a home.** `HOME` (and `XDG_CACHE_HOME`) point to
   `$XDG_RUNTIME_DIR/simurvan-greeter/home`, new at every boot, instead of
   `/`.

9. **Test-only switches.** `/etc/simurvan/e2e/greeter-draws-nothing` makes
   the greeter create no window, and `/etc/simurvan/e2e/shell-draws-nothing`
   makes the shell create no rail and no island. Only the ISO E2E test
   creates them.

## Tests

- Rust: `client.env` on vmwgfx and elsewhere, `env.lua` never names the
  client set, the set in `client-env` equals the one `machine detect`
  writes; doctor's `graphics` check for each state.
- Shell (`tests/greeter_test.sh`, `tests/client_env_test.sh`): the
  watchdog's text login, journal line, retry, memory per GPU and its
  forgetting; Hyprland never gets the set; the push; the shell's restart.
- ISO E2E, new job `gpu`: one unattended install, then each case on its
  own copy-on-write layer over that disk, one after the other, in parallel
  with the other jobs (the install job's disk is only there after its 12
  boots, so reusing it would make the run longer):
  - `vmware`: boot 1 with `-device vmware-svga`. QEMU's device has no
    pitchlock, so Linux's vmwgfx refuses it (probe error -38; QEMU bug
    1037606, "Won't Fix") after taking over the firmware's framebuffer: no
    DRM device, a black screen (run 47066123228). It cannot reproduce
    VMware's vmwgfx at all, so this boot proves what it can: the device is
    there, vmwgfx refused it, the machine layer claims no quirk, and the
    greeter gives the text login with its journal line. Boot 2, on the
    standard VGA, has the software set in a `client.env` of the person's
    own and proves where the set goes (greeter, shell, Nautilus from
    Super+E and from D-Bus: yes; both Hyprlands: no) and a greeter whose
    pixels show it. vmwgfx to `client.env` is the Rust tests' to prove.
  - `watchdog`: the greeter, then the shell, made to show nothing.
- The install job checks that neither watchdog fires on QEMU's standard
  VGA and logs how long each screen took.

## Consequences

- On VMware, the greeter, the shell and every app Simurvan starts draw in
  software; Hyprland keeps its GPU renderer. Slower than GPU drawing, but
  shown. A patch to Hyprland for vmwgfx's handles (full GPU drawing on
  VMware) is a separate decision.
- A greeter that shows nothing costs 20 s and then gives a text login, on
  any GPU, instead of a black screen forever.
- The watchdogs depend on `hyprctl -j layers` naming the layer's
  namespace. A Hyprland that changed that would make every start fall back
  after 20 s; the ISO E2E install job, which runs for every snapshot
  move, catches it before it ships.
- Apps a person starts outside Simurvan's keys and launcher (their own
  binds without `simurvan.client`) get Hyprland's environment, without the
  set; D-Bus-started apps get it anyway.

## Amendment (2026-12-03): the desktop used by its keys, and the time to the shell

The install job proved that the greeter and the shell draw, and that two
apps open. It did not prove the rest of what a person does in the first
minute, nor how long the shell takes after the password.

- **The desktop by its keys.** On boot 1, after the boot is judged clean,
  every step is a key the host types through QMP and every result is read
  back from saman's Hyprland, never from a process list: Super+Enter and
  Super+E map foot and Nautilus on workspace 1; Super+T floats the focused
  window and Super+T tiles it again (`activewindow`); Super+Shift+2 moves
  it to workspace 2, Super+1 and Super+2 show each workspace with its own
  window focused, Super+Shift+1 brings it back and workspace 2 is gone
  (`workspaces`, `activeworkspace`, `clients`); Super+Space opens the
  launcher, found as fuzzel's layer by its pid (`layers`), and Escape closes
  it; the portal's file chooser maps floating, as `rules.lua` asks, and
  answers; Super+Q closes the focused window and then the other. The
  steps hold whether or not the view follows a moved window.
- **A failed step keeps its evidence.** It takes the screen as it was
  (`desktop-fail-N.png`, through the same QMP screendump the pixel checks
  use) and writes `hyprctl -j` of the workspace, window, workspaces,
  clients and layers to the guest's log, which the job publishes with the
  screens as an artifact and on its `e2e/iso-<run>` branch.
- **Login to the shell, measured.** From logind's session-start entry for
  saman (matched by its message id, its `USER_ID` and class `user`, not by
  the wording, which systemd changed) to the first moment `hyprctl layers`
  lists both the island and the rail, asked every 0.2 s. The guest prints
  it (`E2E-TIME login-to-shell-layers`), the runner keeps it, and the run's
  speed summary (ADR 0037) shows it. It is measured, not yet held to a
  budget: a budget comes once a few runs show its spread on the runners.
- Not covered: a person's own keys in `~/.config/simurvan/keys.lua`, and
  the panels' keys (Super+P, Super+comma); the shell's own tests own those.

## Amendment (2026-12-04): the shell no longer waits on power-profiles-daemon at its start

The first measure (PR #109, run 47179946423) was 27,237 ms from the login
to the shell's layers, and the shell's watchdog had said "on the screen"
25 to 29 s after the desktop started in every run on every GPU since it
came, software drawing on VMware's GPU included. The same Quickshell
draws the login screen within 1 s of its Hyprland.

**Where the time went** (run 47198054034, which kept the window's journal,
the shell's log with times, the shell's threads every 0.25 s and both
buses' messages):

- Hyprland was up and started the shell 1.1 s after the login. The shell
  loaded for 1.0 s.
- Then its main thread sat in a futex wait for 25.4 s with no CPU used:
  not drawing, not font scanning, not llvmpipe. Its only call in flight was
  on the system bus: `Introspect` to `org.freedesktop.UPower.PowerProfiles`,
  sent at the first use of Quickshell's `PowerProfiles` (`services/Status.qml`,
  `Connections { target: PowerProfiles }`), whose constructor builds a
  `QDBusInterface` and so introspects synchronously. No reply came; QtDBus
  gave up at its 25 s default, Quickshell asked for the name's owner (none)
  and the shell finished loading. The layers were up 0.4 s later.
- The daemon did not answer because it was not running yet: its unit
  (Arch's `power-profiles-daemon.service`, `After=multi-user.target
  display-manager.target`) waits for `multi-user.target`, so a D-Bus start
  joins that waiting job and the message waits with it, with nothing in the
  journal. In the test, `multi-user.target` is held open by the test itself
  (`iso-e2e.service` is a oneshot it wants). On a person's machine the same
  happens whenever the login comes before `multi-user.target` is reached,
  such as during a slow first boot, or while the daemon cannot start.

Not the cause, by the same evidence: the portals (all started within 1 s of
the login, the shell's portal call answered in 1.3 s), the accessibility
bus, systemd user units waiting on `graphical-session.target` (reached at
+1.2 s in run 47190516802), font caches and software rendering (no CPU used during the wait),
and the watchdog (it did not restart the shell).

**Decision.** The shell makes its first `PowerProfiles` call only once the
daemon answers, which `simurvan status --watch` shows by reading a profile
from it (`power_profile` not null). Until then the profile comes from the
status process, as it already did when the daemon is missing; once the
daemon answers, the shell follows every change live, as before. Nothing in
the shell's load waits on an optional daemon any more. The watchdog is
unchanged (30 s, same restart). The test keeps the journal of the window
from the login to the layers and the shell's log with times, so the next
slow run says where its time went.

**Budget.** The time is held to a budget in the run's speed summary (ADR
0037, amendment of 2026-12-04).

**The test-only switches, read before the first window.** With the wait
gone, the GPU E2E's watchdog case failed on this PR (run 47205294391): the
shell with `/etc/simurvan/e2e/shell-draws-nothing` was on the screen 1 s
after the desktop started, so its watchdog never fired. The switch was read
by a `FileView` whose `loaded` comes from a read on Quickshell's thread pool
(`blockLoading` only blocks `text()` and `data()`), delivered on a later turn
of the event loop. The 25 s wait used to hold the island and the rail back
until that answer had arrived; without it the windows were shown first. Both
switches (shell and greeter) are now read with `text()` in the root's
`Component.onCompleted`, which blocks on the read and runs `onLoaded` before
Quickshell gives the windows their surfaces, so a switched-off shell or
greeter never creates them, as point 9 says. Nothing changes without the
files.

## Amendment (2026-12-05): what doctor says, and the text login's screen

ADR 0050 refines two points of this decision; nothing here is changed in
place. Decision 7: `graphics` no longer says "drawn with the GPU" on a card
Mesa has no 3D driver for (every QEMU display, the firmware's
framebuffer); it says "drawn in software by the CPU", from machine.txt's
new `render` line. Decision 4: the text login the watchdog gives is a
clean screen that says why, names the GPU and how to report it, instead of
the greeter's journal lines and agreety's `/etc/issue`; and a login screen
that never comes up at all is caught outside the greeter, by a deadline.
