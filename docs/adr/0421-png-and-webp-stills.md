# 0421. PNG and WebP stills beside JPEG

- Status: proposed
- Date: 2027-01-02

## Context

A theme's pictures have been JPEG only (ADR 0283): `wallpapers/<n>-<name>.jpg`,
the `wallpaper` key, the manifest's still path, the lock screen's still and
the install allow-list all took `.jpg` and nothing else. Many themes are made
as PNG or WebP: of the community catalog's 7,042 stills about half are not
JPEG, and 557 of its themes have no JPEG still at all (ADR 0420). Converting a
maker's art is not ours to do, so those themes arrived with their colours
only. A PNG or WebP can also be a trap a JPEG name never was: an animated PNG
or WebP, or a header that promises a picture far larger than any screen, which
the shell, the still and the wallpaper changer would decode.

## Decision

- A still picture is `.jpg`, `.png` or `.webp`, lowercase, wherever one is
  named: `wallpapers/<n>-<name>.<ending>`, `wallpaper = "<name>.<ending>"`
  in a theme's file, the manifest's `background.path`, and the install
  allow-list (`simurvan_theme::still::split`, `safe::picture_file`,
  `safe::wallpaper_key_ok`). A JPEG is taken exactly as before: by its name
  and its 16 MiB cap, never read.
- A PNG or WebP is read as far as its header, never decoded there
  (`simurvan_theme::still::check`, the first 1 MiB through a handle that
  follows no link): it must be the kind its ending says, one picture (an
  `acTL` chunk before the first `IDAT`, or a WebP `VP8X` animation flag, is
  refused as moving; a moving background is a film, ADR 0355), at most
  16384 pixels a side and 64 megapixels in all. Each refusal is a typed
  `StillError`.
- One that fails is passed over, never the theme refused (ADR 0398): left
  out of the theme's pictures (`read_pictures`), said by `theme check`
  (`passed_over`), left out by `theme install` and checked again through
  the bytes copied; a `wallpaper` named beside the file that fails is no
  picture (the base colour), and a `background.path` the theme's file names
  that fails is left unused, never put back first. `theme install` copies
  that one background within its byte cap even when it is no still, so the
  installed theme's file still finds it and the install is never refused
  for it; the theme's reader leaves it unused there. The community import
  checks a picture within the same first 1 MiB the installed theme's reader
  reads, so a picture it keeps is one the theme lists.
- The lock screen's still takes a PNG or WebP picture like a JPEG, after the
  same check, held to the same caps as the desktop (16384 a side, 64
  megapixels), so a wide still is never the base colour there; the 8192 a
  side stays for the shell's cached shader frames only; the `image` crate gains its `webp` feature (`image-webp`, pure
  Rust, the crate's own). The wallpaper layer and the changer draw WebP
  through Qt's image formats plugin, `qt6-imageformats`, in `BASE_TOOLS`
  until the aarch64 copy carries it.
- The community import takes PNG and WebP stills byte for byte, named by the
  same rule (`wallpapers/<n>-<stem>.png|webp`); GIF and SVG stay out.
- Built-in themes' pictures stay JPEG (their own bar, ADR 0283 and the
  pictures tooling).

## Consequences

- Themes made with PNG or WebP art wear it on the desktop, under the lock
  screen and in the wallpaper changer; community themes that had only their
  colours bring their pictures.
- No picture is decoded before its size is known, and no moving PNG or WebP
  is ever drawn as a still.
- One more package in the base set (`qt6-imageformats`) and two small
  pure-Rust crates in the CLI's lock (`image-webp` and its `quick-error`).
