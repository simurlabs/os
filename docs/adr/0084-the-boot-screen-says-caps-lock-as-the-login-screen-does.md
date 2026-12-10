# 0084. The boot screen says Caps Lock as the login screen does

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0083](0083-the-boot-screens-passphrase-is-the-wing-that-does-not-count.md) Consequences ("the Caps Lock and layout hint of the login screen is not on the boot screen"), for Caps Lock only
- Builds on: [0081](0081-the-password-field-is-a-wing-that-does-not-count.md) decision 6 (the login screen's hint), [0083](0083-the-boot-screens-passphrase-is-the-wing-that-does-not-count.md) (the boot screen's field is the login screen's, drawn still, in device pixels), [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) (every image of the boot screen is drawn by `make-boot-art.py`; no font in the initramfs)

## Context

A passphrase typed with Caps Lock on is wrong, and on the boot screen
nothing said why: the wing does not show what is typed (ADR 0083), so a
person whose disk refuses the passphrase twice has no way to see that the
letters were capitals. The login screen says it (ADR 0081 decision 6): under
the hairline, in gilt at 0.85, the words "Caps Lock"
(`shell/greeter/Hairline.qml` `hint`, `Zafaran.js` `hint()`), only while it is
on. ADR 0083 left it off the boot screen because the words would have to be
drawn as images for each size.

Saman, 2026-12-10 21:06 +03:30: the boot screen's passphrase gets the Caps
Lock hint; very high quality, clean code; the flagship bar of ADR 0083
(clean, very few effects, nothing regional, crisp at every size, the same
design as the login screen).

What Plymouth gives the script (Plymouth 26.134.222, Arch's and Simurvan's
build, `packaging/plymouth`; and 24.004.60, which has the same code):

- `Plymouth.GetCapslockState()` (upstream commit 3e6d59cb, 2023-06): 1 when
  Caps Lock is on (`src/plugins/splash/script/script-lib-plymouth.c` 97-113:
  `ply_keyboard_get_capslock_state` of the keyboard the script was started
  with). The DRM and frame-buffer renderers answer it from the keyboard's
  own state (`xkb_state_led_name_is_active`, `ply-input-device.c` 494-497) or
  the console's LEDs (`KDGETLED`, `ply-terminal.c` 912-920); the X11 renderer
  does not implement it (always 0). There is no callback when Caps Lock
  changes: the Caps Lock key types no character, so the script must ask.
- The keyboard the script asks is the one Plymouth had when the theme
  started (`script-lib-plymouth.c` 139, `data->keyboard`); the plugin's own
  `set_keyboard` (`src/plugins/splash/script/plugin.c` 449-453) never
  updates it. A renderer's keyboard is freed with the renderer
  (`ply-device-manager.c` 152-177, 196-197): when a graphics driver takes the
  screen from the firmware's framebuffer while the boot screen shows (the
  live ISO's `bochs` replacing simpledrm is one), asking afterwards would
  read freed memory. The same release's display handling tells the script
  of every screen added or removed (`SetDisplayHotplugFunction`; a screen is
  removed, and the script told, before its renderer's keyboard is freed,
  `ply-device-manager.c` 196-197, `plugin.c` 475-484).
- `Image.Text` sets words with the label plugin the initramfs carries:
  Arch's hook copies `label-freetype.so` and one font file, the theme's
  `Font=` or "Sans" as `plymouth-font-file` resolves it at build time, to
  `/usr/share/fonts/Plymouth.ttf` (`plymouth.initcpio_install`). That plugin
  falls back to that file whatever font is asked for when `fc-match` is not
  there (it is not in the initramfs), loads the file's first face, and sets
  words with FreeType's hinting on whole pixels, with no letter spacing.
  Inter as the login screen has it is `Inter.ttc`, 13 MB (the live
  initramfs is 48 of its 56 MiB budget).

## Decision

1. **The login screen's words, in the login screen's place.** While a
   passphrase is asked and Caps Lock is on, the boot screen shows "Caps
   Lock" under the hairline as the login screen does: Inter Regular, gilt
   (`#F0D79C`) at 0.85, at the login screen's size (`Math.max(10,
   Math.round(featherH * 0.6))`) and letter spacing (1), its text box
   centred on the screen, its top `Math.max(3, Math.round(gap * 0.3))` under
   the line. Nothing else: no box, no icon, no animation (the login screen's
   with motion reduced); it appears and goes in one frame. The wing and the
   line do not move or change for it; it is drawn beside them, never over
   them. With Caps Lock off, or no passphrase asked, nothing is there.
2. **At the scale of the hairline.** The boot screen lays the field out in
   device pixels, its hairline Max(1, height / 900) pixels thick: the
   login screen's one logical pixel (ADR 0083 decision 3). The words take
   the same scale k: the login screen's layout at the screen's size divided
   by k, every length (the font's size, its letter spacing, the drop under
   the line) times k, measured from the boot screen's own line. On a 4K
   screen (k = 2) the words are the login screen's at Hyprland's scale 2,
   26 pixels with 2 of spacing.
3. **Drawn, not set at boot.** `make-boot-art.py` draws the words (Inter
   4.1's `Inter.ttc`, the file Arch's `inter-font` installs, checked by its
   SHA-256), shaped with HarfBuzz as Qt shapes them, each character's
   advance widened by the spacing as Qt widens it, the baseline the font's
   ascent rounded to a whole pixel under the box's top, eight times larger
   and reduced by area, so every character stands at its own fraction of a
   pixel as the login screen's renderer puts it: one image for each size
   the bird's ladder gives the words (`caps-<px>.png`, twelve, 22 KB), each
   cropped to its ink, with the text box's width and the ink's offset in
   the script's table. A screen whose words are a ladder size shows the
   drawn pixels; any other the next larger brought down a few percent, as
   the bird and the wing are. Not `Image.Text`: in the initramfs it would
   set the words in whatever one font file the hook copied, hinted to whole
   pixels, without the spacing, or carry 13 MB of Inter.
4. **English, as the login screen says it.** The login screen says "Caps
   Lock" in English in every locale (`Zafaran.js` `hint()`; the greeter
   translates nothing). The boot screen says the same words: nothing
   regional. If the login screen ever says them in the machine's language,
   the boot screen follows with images drawn per language and the
   initramfs's locale, in a decision of its own.
5. **Asked only while it matters, never after the keyboard may be gone.**
   The script asks `GetCapslockState` only while a passphrase is asked: at
   each key and at each frame (Plymouth's 60), so turning Caps Lock on or
   off shows within a frame; at no other time. It counts the screens it
   has at start and at each hotplug; once a screen has gone, it never asks
   again for the rest of the boot (the keyboard it would ask may have gone
   with it, see Context) and says nothing: a hint missing is better than a
   boot screen that stops. Only Caps Lock: the layout's name (the other half
   of the login screen's hint) is not something this Plymouth tells the
   script.

## Consequences

- The passphrase and the password answer Caps Lock the same way, in the
  same words, place and light: boot to login reads as one design.
- Twelve images (22 KB) join the theme and the initramfs; the script reads
  them only when a passphrase is asked.
- After a graphics driver replaces the framebuffer while the boot screen
  shows, the hint is not shown for the rest of that boot. The root cause is
  upstream (the script keeps its first keyboard); a Plymouth that asks the
  current keyboard would let the guard go, in a later change.
- Hyprland's scale is not known at boot: on a screen where it picks
  another scale than k (it reads the panel's size), the words differ from
  the login screen's by that scale, as the hairline does (ADR 0083).

## Test

- `tests/boot_caps_test.sh` (`tests/boot_caps.py`): the real script and
  images in plymouthd on its X11 renderer in Xvfb at 800x600, 1024x768,
  1366x768, 1920x1080, 2560x1440, 2560x1600, 3840x2160, 3440x1440 and
  1200x1920. The X11 renderer does not answer `GetCapslockState`, so a small
  preloaded library (`tests/plymouth/caps_x11.c`) answers it from the X
  server's own Caps Lock (XKB's locked modifiers), which the test turns with
  the Caps Lock key (xdotool); it also counts the asks. With Caps Lock on
  before any ask: nothing drawn, not asked. Asked with it off: no hint.
  Turned on: the words, pixel for pixel as `make-boot-art.py` places them
  (the login screen's place), centred, whole on the screen, under the line
  and clear of the wing; the wing and the line the same pixels as without
  it; nothing on the screen moves between keys; typing with it on; the
  wrong-passphrase ember with it on; turned off: gone, the screen as before.
  After the answer: gone, and no longer asked. CI: the Arch job.
- `tests/boot_screen_test.sh`: the script's table is the one
  `make-boot-art.py` draws (sizes, scale, files), `GetCapslockState` is asked
  only while a passphrase is asked and while no screen has gone, the hint
  hides when the ask ends and when Plymouth quits; every image is pinned
  (`boot-art.sha256`).
- The ISO E2E's encrypted dual-boot install types the passphrase on the
  real boot screen (DRM renderer, the script asking at every frame) and
  holds the boot to the login screen to no black frame, as before.
