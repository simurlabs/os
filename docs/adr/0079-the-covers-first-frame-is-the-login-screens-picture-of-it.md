# 0079. The desktop's cover's first frame is the login screen's picture of it

- Status: proposed (2026-12-10)
- Date: 2026-12-10
- Amends: [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) decision 3 (how the cover's first frame is drawn; what it shows is unchanged); [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) decision 5's last sentence (one more thing the greeter leaves, for the person's session to read)

## Context

Saman, 2026-12-10: the return to the desktop as fast as possible, never a
black or a light frame, the picture the same to the pixel.

ADR 0074 (amended 2026-12-09, "nothing before the cover") holds the
desktop back (`Ui.desktopHeld`: the wallpaper keeps its colour back) until
the cover has swapped its first frame on every screen, so the wallpaper
step of the speed line is exactly the cover's first frame. On the CI VM
(QEMU, `bochs-drm`, Mesa llvmpipe) that frame is the heaviest of the
shell's (the work's root-cause notes, measured on these runs):

| ms from Return | main f4d3332, run 48386814714 (EPYC 9V74, boot 1) | perf/login-adopt a4249ba, run 48422653240 (EPYC 9V74, boot 1) | login bench run 48400658839, main, 5 normal boots (median) |
|---|---|---|---|
| shell (QML loaded) | 1903 | 1993 | 1349 |
| wallpaper = the cover's first frame | 2740 | 3115 | 1664 |
| the wait for that frame | 837 | 1122 | ~370 |
| enter-to-desktop | 3321 | 3699 | 2252 |

The cover's first frame was the login screen's picture drawn again from
its parts (`HandoffCover.qml` with the login screen's `Simurgh.qml`): the
halo (`art/halo-hd.png`, 1131 x 1103, with mipmaps), the bird and its gilt
(`art/simurgh.svg`, `art/gilt.svg`, rasterised at the screen's pixels once
the window had its size, and three more gilt images for the glint, loaded
though never shown), the night and the track: five textures and as many
materials, each a pipeline that llvmpipe compiles on first use (Hyprland's
own log on the same VM: about 80 ms a shader variant), with nothing in
Mesa's or Qt's caches on the first boot.

Measured here before coding (aarch64 sandbox, its packaged Qt 6.8.2 and Mesa
llvmpipe, sway headless, 1280x800, the window's first frame swapped, from
the QML window's creation; shader caches off for "cold"):

| first frame | cold (3 runs) | warm (3 runs) |
|---|---|---|
| the cover drawn (CoverScene) | 504, 563, 640 ms | 155, 184, 180 ms |
| one opaque picture and its strip | 218, 214, 255 ms | 80, 73, 100 ms |
| an empty window (the floor) | 102, 114 ms | 44, 70 ms |

The way that was asked for first, the login screen grabbing its own last
frame at Return, was looked at and not taken:

1. greetd starts the person's session only once the greeter has exited
   (journal of run 48386814714: `start_session` 128.834, the greeter's
   Hyprland gone 128.990, the person's PAM session 129.086). Anything the
   greeter does at Return is added to the login, whole.
2. The greeter's last frame is not the cover's picture: at Return the bird
   starts turning gilt (480 ms) and the halo settles (640 ms), and the
   greeter has left by then. A swap from that frame to the cover drawn
   would be seen.
3. Between the two there is still logind's text mode (ADR 0074, "the gap
   left"): the screen is the night, not the greeter's frame, when the
   cover's first frame comes.

So the picture is made earlier, while the password is typed, from the
cover's own scene rather than the screen.

## Decision

1. **One scene, three uses.** `shell/greeter/CoverScene.qml` is the cover's
   still picture (Zafaran night, the Simurgh held, the track and its fill),
   pure QtQuick, drawn once into a texture of the screen's pixels and that
   texture shown pixel for pixel (`layer.enabled`, `layer.smooth: false`).
   The cover drawn and each picture made of it are copies of one rendering:
   a grab of the scene itself differed from it by one in the last bit along
   the track at ratio 2 (Qt's offscreen pass is flipped: the track's quad
   splits the other way), which the layer removes. Under a software scene
   graph there is no layer (`layer.enabled: GraphicsInfo.api !==
   GraphicsInfo.Software`, as the shell's icons): Qt's software layer draws
   nothing at a pixel ratio other than 1 (Qt 6.12), so a HiDPI screen drawn
   in software had a black cover and black pictures of it; QPainter draws
   the scene and its grab alike without one (ADR 0358, found by
   `tests/greeter_tint_qml_test.sh` at ratio 2).
2. **The login screen makes the picture while it waits.** Once its first
   frame is on the screen, on its first screen only, `Greeter.qml` loads
   `CoverGrab.qml`, which grabs two items it never draws (`opacity: 0`):
   the scene with its track empty (`cover-KEY.ppm`, the whole screen) and
   the track's one row full (`strip-KEY.ppm`, its fill), only once it is
   the screen's size. KEY (`Handoff.coverKey`) is the screen's logical
   size, its pixel ratio and `Handoff.coverArt`, the hash of every file the
   picture is drawn from (`tests/shell_logic_test.sh` holds it to them), so
   a picture made for another screen, by other code or of other art is
   never shown. PPM: no alpha (the cover's texture is opaque and drawn
   without blending), nothing to inflate. Each is written under a `part-`
   name and renamed, the cover first and the strip last, so a strip on
   disk means both are whole. The person can type all the while; the maker
   goes once it has said.
3. **Where.** `/run/simurvan/cover`, made by greetd's unit for the user
   `greeter` (0755) and emptied at greetd's every start, so a picture is
   never older than the greetd that started the session. It holds nothing
   of anyone: no field, no feathers, no text are in the scene it is made
   from (`tests/greeter_test.sh`). Root never reads it. The person's shell
   reads two files from the greeter here, as it already reads the
   greeter's GPU record (ADR 0036): only these two names, decoded by Qt's
   built-in PPM reader, used only when each is exactly the size it must
   be. A greeter that was taken over could put another picture in front of
   the person for the cover's life (under a second): what it can already
   show before the password; nothing it writes is run or parsed beyond the
   image.
4. **The cover shows it.** `CoverFace.qml` (on each screen of
   `HandoffCover.qml`): on the first screen, when the strip is on disk
   (looked for before the first frame, a blocking read of a few hundred
   bytes) and both pictures load, synchronously, at exactly the screen's
   pixels, the first frame is the picture (one opaque texture, nearest,
   unscaled) and the fill drawn from the strip where the scene draws it.
   Otherwise, and on the other screens, the scene drawn (decision 1),
   as before: slower, never another picture. The cover does not then draw
   the bird beneath it: the picture is the scene, so nothing would change on
   the screen, and the work would compete with the desktop's start. The
   speed line says which (`cover=picture|drawn`).
5. **Proof.** `tests/cover_test.sh` (CI, the Arch job): the shell's own
   components in Qt's `qml` runtime in sway's headless backend, each screen
   taken with grim and compared byte for byte, tolerance 0, at 1280x800,
   1920x1080 and 1280x800 at ratio 2, the track empty, partly and wholly
   filled: the cover from the pictures is the cover drawn; the picture is
   the cover drawn with its track empty; nothing is drawn while they are
   made; a strip that is not whole and a picture of another size are
   refused, and the cover drawn instead is the same picture.

## Consequences

- The cover's first frame costs one texture upload and one pipeline, on
  every login after the login screen has been up for a moment (the ISO
  E2E types the password at least 3 s after it is up).
- During the fade the picture fades as one (its strip apart), so the bird
  no longer shows its halo through its wings for a few frames as five
  half-transparent layers did; the cover drawn fades as one texture too.
- The greeter writes the screen's pixels once per start into `/run`
  (1280x800: 3 MB; a 4K screen: 25 MB), freed at greetd's next start.

## Not in this decision

- Hyprland's own start (about 0.7 s on the CI VM) and the session's other
  first frames: the next steps on the critical path.
- A picture for a screen the greeter did not draw (another monitor layout
  in the session): the cover is drawn there, as before.

## Measured

To be filled from this change's ISO E2E install job (`E2E-TIME
enter-to-desktop`, `first=`, `cover=`), compared with main's run
48386814714 (3321 ms) and this branch's base, run 48422653240 (3699 ms).

## Test

- `tests/cover_test.sh`: decision 5.
- `tests/shell_logic_test.sh`: `coverKey`, `coverFiles`, `stripRect`,
  `coverPixels`, `coverDir`; `coverArt` is the hash of the art and code;
  the cover looks for the strip first, says `cover=`, shows the picture
  unscaled, opaque and at once, only when whole and of its size, and draws
  the scene otherwise; the scene is a layer.
- `tests/greeter_test.sh`: the login screen makes the pictures after its
  first frame, on its first screen, for its size and ratio, from items it
  never draws, nothing of the field in them, and renames them in order;
  greetd's unit makes and empties the directory.
- `tests/package_test.sh`: the new files are packaged.
