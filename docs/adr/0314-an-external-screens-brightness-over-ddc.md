# ADR 0314: An external screen's brightness over DDC/CI

- Status: proposed (2026-12-25)
- Date: 2026-12-25
- Builds on: ADR 0189 (the Monitors panel's commands), ADR 0224 (a package the aarch64 copy lacks waits in BASE_TOOLS), ADR 0306 (brightness floor of a backlight)
- Changes files: `crates/simurvan-status/src/ddc.rs` (new), `crates/simurvan-cli/src/{main.rs,shell_cmds.rs}` (`monitors brightness`), `crates/simurvan-system/src/baseline.rs` (`ddcutil`), `system/usr/lib/modules-load.d/simurvan-ddc.conf`, `system/usr/lib/udev/rules.d/70-simurvan-ddc.rules`; tests `tests/ddc_test.sh`, `tests/package_test.sh`

## Context

Item 8.1 of the alpha 3 plan: the Display panel does resolution, rate,
scale, rotation and the layout, but a screen on a cable has no
brightness. A laptop panel's brightness is the kernel's backlight; an
external screen's lives in the screen, reached over the I2C bus in its
cable with DDC/CI (VESA MCCS, feature 0x10, luminance).

Three questions decide how:

- **Which bus.** A machine has many I2C buses: the GPU's, one per
  connector, and the SMBus of the chipset, where memory and sensors sit.
  A write to the wrong one can do harm. Scanning every bus for a screen
  (what `ddcutil detect` does) touches all of them.
- **Who may open it.** `/dev/i2c-N` is root's. The person at the seat
  needs the screen's bus, and nothing more.
- **Who speaks the protocol.** The workspace forbids `unsafe`, and
  addressing a device on `/dev/i2c-N` takes an `ioctl` (I2C_SLAVE). DDC/CI
  also has its timing (40 ms to a reply, 50 ms after a write) and screens'
  quirks (busy, null replies, retries) that a mature tool already handles.

## Decision

1. **The bus is the connector's, by the kernel's word.** `ddc::bus` reads
   the link `/sys/class/drm/card<N>-<connector>/ddc`, which the GPU
   driver points at that connector's bus (`…/i2c-<bus>`). No link, no
   bus: never a scan, never a guess. The screen is found before its bus:
   a connector two cards name is no answer, even when only one has a
   link, since that one may be another screen (Greptile on #371). A connector name is checked (letters, digits,
   `-`) before it reaches a path or a command line.
2. **ddcutil on that bus only.** `ddcutil --bus N --brief getvcp 10` and
   `setvcp 10 V --noverify`, with a 4 s deadline. The brief reply is read
   strictly (`VCP 10 C <current> <max>`, a continuous feature, a maximum
   above 0); anything else is "does not say its brightness", and a screen
   that does not say it is never written. ddcutil says `VCP 10 ERR` for a
   screen without the feature and for an exchange that failed this once,
   on a zero or a non-zero exit (its output is kept for that): it is
   asked again once, and the same answer twice is unsupported (reviews
   on #371). A set or a step looks the bus up once and writes to the bus
   it read, never to another the connector names a moment later. That is
   a bus, not a screen: a screen swapped on the same cable in the
   milliseconds between the read and the write is not told apart. The level is in percent of the
   screen's own maximum (100, 255, 50: screens differ), read before each
   write. ddcutil is in BASE_TOOLS, not base.txt, until the aarch64 lock
   carries it (ADR 0224).
3. **The seat gets a display controller's buses only.** `i2c-dev` is
   loaded at boot (`modules-load.d`), and a udev rule tags an I2C device
   `uaccess` only under a PCI device of class 03 (VGA, 3D, display): where
   GPU drivers put their connectors' DDC channels. logind turns the tag
   into an ACL for whoever holds the active seat. A SMBus hangs off a
   class 0c05 controller and stays root's. As with every `uaccess` device
   (sound, video, input), a seat change takes the ACL away for new opens;
   a bus a process of the former user still holds open stays open until
   it closes it. The rule matches every I2C adapter under a display
   controller, not each channel's kind: on the GPU drivers in the base
   set these are the connectors' DDC and DisplayPort AUX channels, but a
   driver that puts another device (a sensor, a fan controller) on such
   an adapter gives the seat user that device too. The seat user already
   drives that GPU; the chipset's SMBus stays root's.
4. **One command.** `simurvan monitors brightness OUTPUT [VALUE]` prints
   `{"output", "percent", "current", "max"}`: the level now, or after
   `40`, `+5` or `-5` (held between 0 and 100). A step is worked out on
   the screen's own levels and moves at least one when there is room: on
   a screen of 50 levels, 25 is 50 %, and 49 % rounds back to 25
   (Greptile on #371); `+0` keeps the level as it is. An unsupported screen exits 2, as every
   unsupported device does. Not read by `monitors
   list`: a DDC exchange takes tens of milliseconds a screen and seconds
   for one that sleeps, and the Display panel's open is held to 100 ms
   (ADR 0313).

## Not done

- The Display panel's slider for it: a visual change, its render first.
  It will read the level only for an external screen, after the panel is
  drawn, and write it at most every 200 ms while dragged.
- The bar's brightness and the brightness keys stay the laptop panel's.

## Tests

`crates/simurvan-status/src/ddc.rs`: the bus from the connector's link
(and none without one, a link that is not an I2C bus, a bad name, a
connector two cards name), the brief reply read strictly, percent and
raw against the screen's maximum, a step held between 0 and 100 (this
found an overflow at `i16::MAX`), read and set on that bus only, nothing
run without a bus, nothing written to a screen that does not say its
level, `VCP 10 ERR` asked again once and unsupported when it comes
twice, on a zero or a failing exit (any other failure kept), a step of 0 writing the level read, a set and a step writing to
the bus they read though the connector's link moved between (bus
routing only). The CLI's
parser takes `-5`, `+5`, `40` and nothing as the value (`try_parse_from`).
`tests/ddc_test.sh`: ddcutil in the base set, i2c-dev at boot, the
rule's class match (a GPU's class matches, a SMBus never does), no
display-number or scan options, the command wired.

Not checked: a real screen over DDC/CI (no screen here); NVIDIA's own
driver, which may give connectors no `ddc` link (then the command says
so); a screen behind a dock or an MST hub.
