# 0014. Graphical login: greetd and Simurvan's own greeter

- Status: accepted; what the login screen shows superseded by [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) (the Simurgh and one field on Zafaran night)
- Date: 2026-11-29

## Context
An installed Simurvan booted to a text login on tty1; after the password,
`~/.bash_profile` started Hyprland. Saman wants the machine to go from the
firmware logo straight to a graphical login and from there to the desktop,
with the password set during the install, and explicitly no SDDM: the
login screen is part of Simurvan's identity, like the shell.

Display managers (SDDM, GDM, LightDM) bring their own toolkit, theme
engine and session model. Autologin with a lock screen starts the user's
session before anyone has authenticated.

## Decision
- **greetd** does only what a login daemon must: PAM, sessions, the VT. It
  has no look of its own.
- **The greeter is Simurvan's**: `/usr/share/simurvan/shell/greeter.qml`,
  Quickshell with the shell's own components and theme tokens, talking to
  greetd through `Quickshell.Services.Greetd`. It runs in a minimal
  Hyprland (`/usr/share/simurvan/hypr/greeter.lua`: no binds, no
  animations), as the `greeter` user. It shows the name Simurvan set in
  Libron (OFL, shipped unmodified from its upstream release, checksum
  pinned in iso/build.sh), the time in the machine's time zone (chosen in
  the installer) and its locale's format, no date, and two slow drifting
  lights in the theme's accent and turquoise. After a good password it asks greetd
  to start `/usr/lib/simurvan/session` (Hyprland), and the greeter's
  compositor exits.
- **Never locked out.** `/usr/lib/simurvan/greeter` runs the graphical
  greeter; if Hyprland or the greeter fails (no usable GPU, a broken
  update), it hands the VT to greetd's text greeter `agreety`, which starts
  the same session. The next time, it tries the graphical one again.
  tty2 to tty6 keep their text logins.
- **greetd's configuration is ours**, `/usr/share/simurvan/greetd.toml`,
  through a drop-in on `greetd.service`; `/etc/greetd/config.toml` (owned
  by the greetd package) is left alone.
- **Quiet, fast boot.** systemd-boot waits 0 seconds (its menu, with the
  fallback and snapshot entries, opens while Space is held); the kernel and
  systemd print only errors (`quiet loglevel=3 rd.udev.log_level=3
  systemd.show_status=auto`), no cursor blinks on the console.
- The password comes from the installer, as before; the user logs in with
  it on the greeter.

## Consequences
- What the user sees from power-on: firmware logo, a moment of black, the
  Simurvan login.
- Boot messages are hidden; when a boot fails, holding Space and editing
  the entry (`e`) shows them. The fallback entries (ADR 0010) copy the
  normal entry's options, so they are quiet too.
- The ISO end-to-end test checks the greeter comes up, types the password
  on it and checks the desktop starts; its screenshots show the greeter.
