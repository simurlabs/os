# ADR 0250: The lock screen is one field

- Status: proposed (2026-12-20)
- Date: 2026-12-20
- Changes: the layout of the skel `hyprlock.conf` (ADR 0137 keeps it the person's); builds on ADR 0245 to 0249 (the shell's own look)

## Context

The lock screen was a big clock, the date and a rounded field on the
theme's flat base colour. On 2026-12-20 Saman asked for a lock screen that
is very clean, simple and its own: no clock, no date, no name, no picture,
no emblem; only the password field and the keyboard being typed in.

## Decision

1. The skel `hyprlock.conf` draws the desktop's wallpaper (the theme's
   own; none: the base colour), blurred whole (four passes of size 9, a
   little noise, brightness 0.86; Saman asked for a full, soft blur), dimmed
   by one veil of the base colour, and
   one thing on it: a square card that is the password field (440 x 64),
   the theme's surface, edged by its hairline; no shadow (a drawn shadow
   smudged on the light themes).
2. What is typed draws one line in the accent: each letter is a dash,
   joined to the next, growing from the middle (`dots_text_format`). It
   says how much has been typed and nothing else.
3. The card's foot, joined under the field (440 x 32), names the keyboard
   layout being typed in (`$LAYOUT`): a password typed in the wrong layout
   is the commonest wrong password. It sits on the card, so it reads on a
   bright wallpaper too. Caps Lock is said in words under the card, as
   before (audit RX-UI-12).
4. The placeholder is "Password" in the theme's muted colour; a wrong
   password turns the edge to danger and says "That password did not work".
5. The theme file gains `$simurvan_subtext`, `$simurvan_muted_hex`,
   `$simurvan_danger_hex` (for markup), `$simurvan_border_width`,
   `$simurvan_wallpaper` (empty without one) and `$simurvan_scrim` (the
   veil: base at 0x73 on dark, 0x52 on light). Every earlier name
   stays, so a lock screen someone changed keeps following the theme.
6. A `hyprlock.conf` that is exactly an earlier skel file (its SHA-256 is
   one of `HYPRLOCK_EARLIER_SKELS`) is replaced by the new one once, at the
   next `simurvan theme apply`, and said; a changed one is never written.

## Consequences

- Nothing on the lock screen but the field, the layout and Caps Lock.
- No new program; hyprlock draws it all. Drawn in software (ADR 0243) the
  lock screen runs its existing copy without blur, so a machine without a
  GPU still locks at once; there the wallpaper is sharp under the veil.
- Not checked: a GPU, a real screen, a real session or real hardware.
  The previews are the real hyprlock (0.9.8) in a headless compositor with
  software rendering; there `$LAYOUT` has no keyboard to read, so the
  preview's copy names English (US).

## Tests

- `simurvan-theme`: `the_lock_screen_gets_its_card_wallpaper_and_veil_from_the_theme`;
  `the_lock_screen_render_is_the_variables_the_skel_file_uses` (every name
  the skel file uses is defined, every earlier name stays).
- `simurvan-cli`: `an_untouched_earlier_lock_screen_takes_the_new_look_once`.
- `tests/lock_test.sh`: the skel file has no clock, no date, no name, no
  picture; one field; the layout as the card's foot; the blur.
