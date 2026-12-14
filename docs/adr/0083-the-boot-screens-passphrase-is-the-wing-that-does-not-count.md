# 0083. The boot screen's passphrase is the wing that does not count

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) decision 9 (the boot screen's passphrase field: how it is drawn, not where or by whom); the installed system's part of [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md)'s note that it "keeps Plymouth's own device scale for now"
- Builds on: [0081](0081-the-password-field-is-a-wing-that-does-not-count.md) (the login screen's wing; its Consequences left the boot screen to this decision), [0024](0024-disk-encryption-and-choices-by-keyboard.md) and [0034](0034-boot-screen-holds-the-prompt.md) (the passphrase is asked on the boot screen)

## Context

The passphrase of an encrypted disk is asked on the boot screen, in
Plymouth's script (`system/usr/share/simurvan/boot/plymouth/simurvan.script`).
Its field still counted, as the login screen's did before ADR 0081: the
hairline grew a step for each character up to 32
(`bird_w * 0.36 + Math.Min(count, 32) * bird_w * 0.03`), so a glance over
the shoulder read the passphrase's length off the line, and the script
meant to draw a feather a character up to 24. Those feathers never showed:
the script made their sprites in a variable first set inside the callback,
which Plymouth's script makes the callback's own, so they were dropped when
it returned (`tests/boot_wing.py` against the old script: the line grows
117, 121, 135, 153 pixels long with 1, 2, 5, 8 characters at 1920x1080, and
no feather is drawn). The two screens of one design, boot and login, no
longer drew one field.

Saman, 2026-12-10 18:05 to 19:09 +03:30: the boot passphrase screen is a
flagship piece. Clean and simple, very few effects, "creatively clean";
nothing regional by default; clearly beyond the third-party distro's Plymouth unlock
screen (a pixel logo, a lock icon, a boxed field with an eye), never a copy
of it: no box, no lock. The login screen's fixed wing (13 feathers, 7 lit,
a pattern turning at each key, one line length), without animation,
consistent with the login screen so boot to login reads as one design. A
wrong passphrase: a calm, static ember state, then empty. Pixel-exact
alignment and centring; crisp at every size, 1x, 2x and 4K; the feathers'
geometry the login screen's in proportion; precise on every resolution,
monitor and physical size, sized from the display's physical density where
Plymouth exposes it, else from its resolution, geometry snapped to whole
device pixels; pixel tests at 800x600, 1024x768, 1366x768, 1920x1080,
2560x1440, 2560x1600, 3840x2160, an ultrawide 3440x1440 and a portrait
1200x1920. No regression to boot time or to the black-frame handover.

Plymouth's script draws images only: it crops, scales and rotates them
(bilinear, and a rotation keeps the image's own size, so a turned feather
is clipped), it has no mirror, and it has no clock for animation other than
its refresh callback. It tells the script the screen's size and place and
nothing of the screen's physical size or density (its functions: Window
GetWidth, GetHeight, GetX, GetY, the background colours, Sprite, Image,
Math, Plymouth's callbacks and GetCapslockState).

## Decision

1. **The boot screen's field is the login screen's, drawn as the login
   screen draws it with motion reduced (ADR 0081 decision 7).** Under the
   bird, over the hairline, the wing of 13 feathers, always all of them;
   with nothing typed every feather rests at 0.16 of its light and the line
   is at rest (`lineRest`); anything typed lights 7 of them, feather i when
   (i x 5 + turn) mod 13 is under 7, and opens the line to one length
   (`lineOpen`), whatever the length of the passphrase. Each character
   typed or taken away moves the turn on by 3; each ask starts its turn at
   a random place (Plymouth's `Math.Random` and the frame the ask came at),
   so a pattern says nothing of how many keys were pressed either. No box,
   no lock, no eye, no word; nothing else on the screen.
2. **To the pixel.** The field is laid out from the login screen's own
   layout (`shell/greeter/Zafaran.js` `layout` and `wingPlaces`), computed
   from the screen's size in the script: the login screen's bird width
   (not the boot screen's bird image, which may be a pixel or two wider),
   the line's place and lengths, each feather's foot, lift, size, turn and
   mirror, every one rounded as the login screen rounds it (a feather of
   odd width stands half a pixel right, as Qt puts it), every edge of every
   image on a whole device pixel. The two screens' wings stand in the same
   places at every size.
3. **Crisp, never turned or stretched at boot.**
   `packaging/art/make-boot-art.py` draws the wing from the feather's own
   shape (the polygon `feather()` draws for the login screen's
   `feather.png`), stretched, mirrored and turned as the login screen
   stretches, mirrors and turns that image, 32 times larger, each layer
   eight times larger and then reduced by area: one sheet
   (`wing-<bird height>.png`) for each height of the bird's ladder (the
   twenty screen heights the bird itself is drawn for, ADR 0070), 26 layers
   stacked, each the whole wing's width with one feather in its place, the
   13 saffron then the 13 in ember. The script crops a layer and places it:
   on a screen of a ladder height, the feathers are the drawn pixels; on any
   other, the next larger sheet brought down a few percent, as the bird is.
   The script never rotates an image. The hairline is the login screen's
   `line.png` (and `line-ember.png`), Max(1, height / 900) pixels thick,
   which is the login screen's one logical pixel at the scales Hyprland
   picks by itself for those screens.
4. **Its size follows the screen, in device pixels.** Plymouth's script is
   not told the screen's physical size or density (see Context), so the
   physical density cannot size it; the resolution-based fallback is the
   one the bird and the login screen already use: every length is a share
   of the screen's height (the bird a third, never wider than half the
   width), so on every monitor the bird and its wing fill the same share of
   the panel, at boot and at login alike, with the login screen's floor of
   12 pixels for a feather. The installed system's `plymouthd.conf` gets
   `DeviceScale=1`, as the live ISO's has had (ADR 0070): Plymouth's own
   scale, which it picks from the panel's size in millimetres, would have
   the script lay out half the pixels and Plymouth stretch every image
   twice its size on a HiDPI screen, soft. A new install writes it; an
   installed system keeps its file until its owner changes it.
5. **Still.** Nothing in the field moves: a key changes which feathers are
   lit and which line is shown, and sends the bird's own glint across the
   bird (ADR 0072 decision 4, the login screen's too). While the passphrase
   is asked the halo holds the breath it had and no mote rises, so nothing
   on the screen moves but the answer to a key. No glint runs along the
   line: Plymouth's script would have to move it frame by frame.
6. **A wrong passphrase: ember, still, then empty.** Plymouth is not told
   that a passphrase was wrong; systemd asks the same disk again with the
   same prompt. So when the same prompt is asked right after an answer to
   it, the feathers that answer lit are drawn in ember over the wing at
   rest, still, and the line is ember and at rest: the field is empty. The
   next key ends it. Another prompt after an answer (a second disk) shows
   no ember.
7. **What a key costs.** The line's four images and the 26 layers are made
   once per screen size (again only if the screen changes); a key sets the
   opacity of 26 sprites and picks one of the line's images: it makes no
   image.

## Consequences

- From power-on to the desktop one field: the passphrase and the password
  are the same wing, in the same places, lit by the same rule; the boot
  screen's is the login screen's with motion reduced. ADR 0072 decision 9
  holds again.
- Twenty sheets (300 758 bytes, PNG) join the theme, and with it the
  initramfs (the live initramfs was 48 of its 56 MiB budget on #183's
  build); `feather.png` leaves the theme (the login screen keeps its own).
  The images are loaded only when a passphrase is asked.
- The Caps Lock and layout hint of the login screen (ADR 0081 decision 6)
  is not on the boot screen: it needs the words drawn as images for each
  size; Plymouth's script can read Caps Lock (`GetCapslockState`).
- What the screen still says, as any field that answers a key must: that
  something is typed, and that a key was pressed.

## Test

- `tests/boot_wing_test.sh` (`tests/boot_wing.py`): the real script and
  images in plymouthd, on its X11 renderer in Xvfb, at 800x600, 1024x768,
  1366x768, 1920x1080, 2560x1440, 2560x1600, 3840x2160, 3440x1440 and
  1200x1920; the passphrase asked with `plymouth ask-for-password`, keys
  typed with xdotool, the screen read back: the wing whole, centred,
  between the bird and the line, every pixel a key changes inside a lit
  feather's place as the login screen draws it; with nothing typed none
  lit and the line at rest; at 1, 2, 5, 8, 13, 14, 24, 27, 32, 33, 40, 53,
  64, 66, 79, 92 and 100 characters 7 of 13 lit in the wing's pattern,
  turning by 3 a key, the line the same pixels at every length, the same
  picture as every length 13 keys from it; nothing moves between keys; a
  wrong passphrase in ember, the next key not; another disk not. CI: the
  Arch job.
- `tests/boot_screen_test.sh`: the field's layout is the login screen's
  (the script's formulas against `Zafaran.js`), the count reaches the
  screen only as "anything typed" and the pattern's turn, the wing's
  constants agree in the script, `Zafaran.js` and `make-boot-art.py`, the
  sheets are the ones the script names at the sizes it reads, the script
  never rotates an image, the installed system has `DeviceScale=1`; every
  image is the one `make-boot-art.py` drew (`boot-art.sha256`).
- `crates/simurvan-install-core` (`a_whole_install_runs_every_step_…`):
  the installed `plymouthd.conf`.
- The ISO E2E's encrypted dual-boot install types the passphrase on the
  real boot screen and holds the boot to the login screen to no black
  frame, as before.
