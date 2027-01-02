# 0420. Community themes, imported as Simurvan themes

- Status: proposed
- Date: 2027-01-01
- Builds on: ADR 0283 (a theme's pictures), ADR 0354 (install: data only), ADR 0355 (films), ADR 0378 (contrast after), ADR 0381 (theme.toml), ADR 0398 (a theme is just a folder), ADR 0399 (checks are notices), ADR 0404 (the Themes room), ADR 0418 (one list of themes)

## Context

Saman, 2027-01-01: the public theme registry of another desktop's community
lists 1,191 themes, each made by its own author in their own repository,
each checked by the registry at one commit. He wants them usable on
Simurvan, done properly: an import layer, not a second format; Simurvan's
own themes first and the default; every imported theme as readable as
Simurvan's own; nothing that runs; nothing that could read as a copy of
another desktop; and nothing that gives the registry's people or the
themes' authors reason to complain.

The registry's facts, read on 2027-01-01 from its `catalog.json` (schema
1) and its client's source:

- each entry gives the slug (the install name), title, author, mode,
  hue, tags, stars, licence as the repository states it (`null` for 429
  of 1,191), the repository (all on GitHub), the checked commit, the
  files at that commit, the full palette, and 480 px and 1200 px previews;
- a theme's palette is `colors.toml` (1,181 themes), a `theme.toml` with
  `[colors]`, `[dark.colors]`, `[light.colors]` (3) or, in the oldest, only
  an `alacritty.toml` (9); `light.mode` marks a light one;
- its stills are in `backgrounds/` (and `backgrounds/light|dark/`), its
  films in `backgrounds/intros/` and `backgrounds/loops/` named for their
  still; 3,607 of its 7,042 stills are JPEG, the rest PNG, WebP, GIF or SVG;
- a supertheme adds sections that restyle that desktop (`[hyprland]`,
  `[bar]`, `[dock]`, `[desktop]`, `[lock]`, `[windows]`, `[shell.*]`,
  `[icons]`, `[cursors]`) and folders of icons, cursors, fonts, a
  screensaver shader, splash pictures and a startup sound.

## Decision

### The rule: colours, pictures and films; Simurvan's own everything else

An imported theme brings its palette, its pictures and its films, and
nothing else. Simurvan's bar, windows, lock screen, launcher, menu,
fonts, icons, cursors, spacing, corners, borders, motion and behaviour
stay Simurvan's own, recoloured by the roles grown from that palette. No
section of a supertheme restyles Simurvan; none maps cleanly onto a
Simurvan role, so none is taken, and each is listed in the theme's import
report with the reason. A theme's art is never changed: a picture is
kept byte for byte or left out.

### 1. The reader and adapter (`simurvan_theme::import`)

A new module of the theme crate, pure (no network, no writes):

- `import::palette` reads the one palette file, as data: `theme.toml`
  first, else `colors.toml`, else `alacritty.toml` (only its `[colors]`
  tables; a program or font it names is never read). It detects the form
  explicitly: a file carrying `schema`, `schema_version`, `format` or
  `format_version`, or a `theme.toml` with none of `[colors]`,
  `[dark.colors]`, `[light.colors]`, is of a form it cannot know and is
  refused whole (`ImportError::UnknownVersion`), never half imported.
  Colours are read as `#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb()`, `rgba()` or
  `0x`, alpha dropped; canonical names over the older short ones (`bg`,
  `fg`, ...), for a value naming another key too (a canonical key's
  reference wins over a short alias's colour); a value naming another
  key is followed one step; a key that
  is no colour is listed in the report. A palette without `background`
  or `foreground` is refused (`MissingColour`).
- `import::adapt` writes one plain schema 1 `theme.toml`
  (docs/THEME-SPEC.md) per mode. A theme with both modes is two themes:
  the mode to start in is named for the slug, the other `<name>-light` or
  `<name>-dark`. The mapping, exactly:

  | Simurvan | From the palette, first found |
  |---|---|
  | `[seed]` base, text, accent | `background`; `foreground`; `accent`, `blue`, `color4` |
  | `[seed]` second, danger | `cyan`, `color6`; `red`, `color1` |
  | `[colors]` base, text, accent | as the seeds |
  | `accent_soft` | `selection` |
  | `turquoise` | `cyan`, `color6` |
  | `success` | `green`, `color2` |
  | `warning` | `yellow`, `color3` |
  | `danger` | `red`, `color1` |
  | surface, raised, border, subtext, muted | grown in OKLCH from the seeds (never written) |
  | `[terminal]` ansi 0-7 | `background`, `red`, `green`, `yellow`, `blue`, `magenta`, `cyan`, `foreground` (each else `color0`-`color7`) |
  | `[terminal]` ansi 8-15 | `muted` (else `color8`), `bright_red` ... `bright_cyan` (else `color9`-`color14`, else the normal one), `bright_foreground` (else `color15`, else `foreground`) |
  | `display_name`, `description`, `author` | the catalog's title, description and artist, else `[theme]`'s; kept as Simurvan keeps words (`safe::words_ok`) or left out |
  | anything else | not taken; said in the report |

  The terminal's colours are written only when the palette has all
  sixteen; else they are grown from the roles.
- Readability is Simurvan's one rule (4.5:1, ADR 0381), measured as the
  desktop wears a theme (ADR 0399): `readability::any_failing`, then
  `Theme::lift_unreadable`. A theme that reads is worn as written; one that
  does not is worn lifted in lightness only and the worst pair is said.
  When a written colour cannot be made to read even lifted (8 of 1,191:
  a selection the words vanish on, or a muted terminal colour), the
  adapter grows it instead, one step at a time (`adapt::Written`:
  selection, then the terminal's colours, then everything but the seeds),
  so no imported theme is ever worn unreadable. One that still does not
  read with only its seeds written is refused (`ImportError::Unreadable`),
  never imported; the catalog's badge says it will not read. Over the
  whole catalog of 2027-01-01 (docs/theme-import-contrast.md): 178 read
  as written, 1,013 are worn lifted, none is short.
- `import::plan` decides every path of the theme's repository from the
  file list alone, before a byte is downloaded: the palette file; one
  preview (Simurvan's order, ADR 0404, of those within the picture cap);
  `LICENSE`, `COPYING` and `README`, which travel with the art; JPEG, PNG
  and WebP stills (PNG and WebP since ADR 0421), numbered and named by
  Simurvan's rule (`wallpapers/<n>-<stem>.jpg|png|webp`, ADR 0283; `.jpeg`
  only renamed); and
  the films of those stills (`backgrounds/intros|loops/<stem>.mp4|webm|mkv`,
  `.m4v` written `.mp4`, ADR 0355; of two films for one still and kind,
  the first of `.mp4`, `.webm`, `.mkv`, `.m4v` is kept and the other
  said). Everything else is left out and said:
  code of any kind, shaders (Simurvan never takes GPU code from a theme),
  other apps' configs, icons, cursors, fonts, sounds, screensavers, PNG,
  WebP, GIF and SVG stills (never converted), a film tied to no still. A
  link or a submodule is never followed; an executable bit is never kept
  (every file is written 0644, which settles that open question for
  imports). A path that climbs out of the folder refuses the theme. Caps:
  512 KiB for text, 16 MiB for a picture (`install::MAX_PICTURE`), 128 MiB
  for a film (`install::MAX_FILM`), 24 pictures, 64 files
  (`install::MAX_FILES`), 512 MiB in all.
- `import::catalog` reads `catalog.json` strictly: `schema_version` must be
  1 (else refused whole); each entry's keys must be of their types, its
  slug of the registry's form, its commit 40 hex digits, its repository
  `https://github.com/<owner>/<repo>` with plain parts (nothing that reads
  as a git option or transport), its previews under the catalog's own
  address's `previews/` as plain parts only (no empty or dot part, no
  query or escape), so a preview's cache path never leaves the cache; an entry that is not is left out whole. Search is every typed
  word in the title, slug, artist, hue (a colour is found by its hue) or
  tags; filter by mode; sort by stars, newest or name. How an entry will
  read (the readability badge) is known from its palette alone, by the
  same `import::convert` the install runs.
- `import::source` is the one place the registry's name is kept, as hex
  (`registry_name`), and its address is built from it (`catalog_base`),
  so the name is written nowhere in the tree and
  `tests/no_foreign_os_names_test.sh` holds with no exception. What people see is
  `LABEL` ("Community themes"), `SOURCE` ("From the public theme
  registry", small, under each theme) and each theme's own title, author,
  repository and licence ("No licence stated" when none is). Nothing
  claims affiliation or endorsement.

### 1a. Brand pictures left out (amended 2027-01-02, Saman)

Many community themes carry a wallpaper that is the other desktop's
name or wordmark. Simurvan never wears one: each such picture is left
out of the imported theme's pictures whole, never edited (a theme's art
is never changed), and the report says `<path>: brand wallpaper`. A film
whose picture is left out goes with it. A theme left with no picture
installs all the same and wears its palette's background, as any theme
without pictures does.

The survey, of the catalog of 2027-01-02 (1,211 themes; each theme's
file list read from its repository at the catalog's commit, the
pictures fetched and looked at): 8,986 files under `backgrounds/` in
1,207 themes; 207 of them, in 111 themes, carry the name in their file
name (66 PNG, 66 WebP, 33 JPEG, 42 MP4). Most are one design: the
wordmark, centred, on a flat colour, drawn again in each theme's own
colours, so no two are the same bytes (206 distinct files; one is
shared by two themes); the rest set the wordmark or its mark in a scene,
or are a cheat sheet or a poster naming it. No brand file was found
byte for byte under another name. Of a random 1,046 of the 6,711
distinct stills not so named, one more is the centred wordmark. Leaving
the named files out leaves 5 themes with no picture.

`import::brand` decides, with nothing from the network and no reading
of text in pictures:

- by name, in `import::plan`, before a byte is fetched: a file under
  `backgrounds/` whose file name holds the name, in any case (the name is
  kept as hex in `import::source` only, with the catalog's address, so
  it is written nowhere in the tree);
- by sum, once fetched: the SHA-256 of each of the 206 named files
  (pictures and films), `brand-marks.txt`;
- by likeness, once fetched, for a still under another name: a band
  hash of its middle (x 25 to 75 %, y 38 to 62 %, a grid of 25 by 8
  cells' mean lightness) that records where the next cell is lighter
  and where darker, 384 bits. A copy resized, recompressed or in other
  colours keeps the bits, and one inverted (light on dark, dark on
  light) swaps the two halves, which the distance allows for. It is
  held against the hashes of the 10 distinct centred-wordmark pictures
  (`brand-marks.txt`, hashes only, never the pictures): within 44 bits
  is the brand. Over the survey, the 66 centred wordmarks came within
  17, and every other picture, named or not, stayed beyond 95; a
  picture of flat colour is as far as a mark has bits, and every mark
  has more than 120. A picture that does not decode, or is larger
  than a still may be (ADR 0421's caps, held by the decoder for a JPEG
  too), is judged by name and sum alone.

The theme's preview is judged the same way, and last, after its
pictures: a preview that is a brand file by sum or likeness is left out
as `brand wallpaper`; and a preview of a theme one of whose pictures or
films was left out as a brand wallpaper is left out too, as
`a preview of a brand wallpaper left out`, whatever its own pixels,
since a preview is a picture of the desktop and would show it. No
preview is drawn in its place: the switcher's card then shows the
theme's own first picture, or its palette strip when it has none (ADR
0404), exactly as for Simurvan's own themes, which ship no preview.

The tests hold this on pictures made in the test, never the real ones:
a wordmark-like pattern hashes as the survey's prototype hashed it, a
copy of it larger, in other colours or inverted is caught, a flat
picture and a gradient are not; and a picture drawn from a shipped
hash alone is left out by the install, with its film, leaving a theme
that reads with its colours; the same picture as the preview is left
out, and so is an ordinary preview beside a brand-named picture. Both
modes share the one preview, so every mode's pictures and films are
judged before any preview is: a brand wallpaper found only under one
mode's folder leaves the preview out of both (review on #519).

### 2. Install and update (`simurvan theme install <slug>`, `theme update`)

Plugs into the install that exists (`crates/simurvan-cli/src/theme_manifest.rs`):
a bare word (no `/`, no `:`, not starting with `.`) is a catalog slug; a folder or git URL
installs as before. The theme is fetched from the author's own
repository, never from the registry, at the commit the registry checked:
`git fetch --depth 1 --filter=blob:none <repo> <commit>` (git verifies
every object against its id, so the commit is the pinned one or nothing),
the tree is read with `git ls-tree -r` (no sizes: git would fetch every
blob to give them), the files a plan may take by their paths alone are
fetched and no other, in one pack held to 512 MiB on disk (a file size
limit stops git beyond it), and `import::plan` then decides with their
real sizes; each taken blob is read with `git cat-file` under its size
cap, nothing fetched by it. No
checkout: no link or hook is ever made on disk. The converted theme is
written by `theme_manifest::place` (staging folder, one rename): a normal
folder of one's own, `~/.config/simurvan/themes/<name>/`, with its
`theme.toml`, `wallpapers/`, `backgrounds/`, preview and licence, and a
hidden `.import/` holding `origin.toml` (slug, repository, commit, the
palette file it came from, and the SHA-256 of every file written),
the original palette file and `report.txt`. From then on it is read,
listed, watched, worn, checked and removed exactly as any theme of one's
own (`Theme::from_folder`, `Roots`, `theme apply`, `theme check`, `theme
remove`); no code downstream knows it was imported except the switcher's
section.

- Never over one's own: a folder of that name without `.import/origin.toml`
  is refused; `theme update` replaces only an imported theme whose every
  file still has the sum it was written with (one the person changed is
  left, and said), moves it to the commit the catalog lists now, and
  leaves a theme no longer listed as it is, said "no longer listed". One
  the person renamed is theirs: kept as it is and said, and no second is
  installed beside it under its old name.
- An imported theme never takes a shipped theme's name (`-imported` is
  added: `sunset-imported`), so it never wears over one of Simurvan's;
  nor a name its other mode was just given, so two modes never share a
  folder.
- `--dry-run` for both prints what would be fetched, written and left out,
  and writes nothing in one's themes. Each theme is staged beside them
  (every file new, 0644, never through a link) and published by one
  rename; an unchanged imported theme is exchanged with the new in one
  step (ADR 0423). `--dry-run` with a folder or git address is refused
  (nothing is done), never a real install. `--progress` says `progress <done> <total>` on
  stderr, for the menu: steps of the whole install out of 1000, the
  download (read from `git fetch --progress`) the first 900 and writing
  the files, the palette counted, the rest; it starts at 0 before anything
  is fetched, never goes back and ends at 1000 once published (review on
  #517).
- A theme of one's own kept as a single `<name>.toml` is never hidden by
  an import of that name (a folder would be read first): the install is
  refused, as for a folder of one's own (review on #517).

### 3. The catalog in the menu ("More themes")

Browsing and installing live in the menu, not the switcher (Saman,
2027-01-01): an action `shell:menu catalog` in
`system/usr/share/simurvan/actions.json`, group Style, titled "More
themes", opens a menu section of its own (`shell/launcher/catalog/`,
loaded as the other sections are), its window about 75% of the focused
screen (clamped) while the menu itself keeps its size. It is a grid of
cards, each its 480 px preview, title, author and a palette strip drawn
from the palette (so a card is whole when its picture fails); the chosen
card shows the 1200 px preview, the author with a link to their
repository, the licence, the source line, the readability badge
("Readable", "Auto-fixed" or "Warn") and the download size, and Enter
installs and wears it with progress. Typing searches; Tab goes through
all, dark and light; a key cycles the sort. The data comes from one
backend, `simurvan theme catalog --json` (filters, sort, the badge, each
entry's preview paths), so any shell can use it.

As built (2027-01-02): `menu:catalog` follows Themes in the Style
group; the page is `shell/launcher/catalog/CatalogView.qml`, its data
`services/Catalog.qml` with its sums and words in
`services/CatalogLogic.js` (tests/shell_catalog_test.sh runs them under
node). Its card is `catalogCard` in Launcher.qml: three quarters of the
screen it opens on, never smaller than the menu's card (980 by 600) nor
larger than 1760 by 1100; the menu's own card keeps its one size and
hides while it shows. Each page of 60 is read first from the disk
(`--offline`), at once, then from the network with its previews
(`--previews`), so the page opens fast and works offline; the next page
is read when the choice nears the end. Words from the catalog are drawn
as plain text. Keys: typing searches, arrows choose, Enter installs and
wears (`theme install <name> --progress`, then `theme set <name>`;
a theme installed already is worn as it is, never fetched again), Tab
and Shift+Tab go through All, Dark and Light, Ctrl+S changes the sort,
Esc clears the words then closes, Backspace with no words goes back;
Ctrl+Tab and Ctrl+1 to Ctrl+4 still move between the menu's tabs (the
card shares the pages' `pageTabKey`, and the page leaves those keys to
it before Tab's filter); a click on the wear button gives the search
field its keys back, so typing still searches. The next page asked
while a page is read is asked once that one is done. A page asked while another is read waits for
it (never overwriting the ask being read, so no answer shows under new
words); each opening shows the saved cards at once and reads them
again; the large previews are kept by a theme's own name only
(`previewOf`, `withPreview`, no prototype), so a theme named
`constructor` or `__proto__` has its preview too. The
Themes room adds " · Community themes" under such a theme's name.

### 4. The switcher

An imported theme is a theme of one's own; `theme list --json` says so
(`origin: "community"`, the section label, the source line, author,
licence, repository, and `listed`), and lists imported themes last, after
the built-in, installed and other own themes. The Themes room shows them
in that order under the section's label. Nothing else about the room
changes.

### 5. The network, politely

Only on a person's action: opening "More themes", `theme install`,
`theme update`. Nothing in the background. `catalog.json` and the
previews are kept in `~/.cache/simurvan/theme-catalog/`, asked again with
its `ETag` (`If-None-Match`) at most once an hour; previews once
ever (their address holds the commit, and only its plain parts make
its path, always inside the cache). A reply that is not a readable
catalog never replaces the copy kept, nor its `ETag`, and is asked again
next time. At most four downloads at a time,
with a User-Agent naming Simurvan, its version and its project address.
On any failure the copy on disk is used; with none, the menu says it
cannot reach the catalog. `SIMURVAN_THEME_CATALOG_URL` stands in for the
address (a mirror, tests).

### 6. Guarantees

- **Simurvan's identity.** Simurvan's own themes are always first, in
  the room and in every list (`Roots::names`: built-in, installed, own,
  imported). First run, reset and the configured fallback only ever name
  a built-in theme; nothing chooses an imported one but the person. An
  imported theme never wears over a shipped one. It changes colours,
  pictures and films only; every other part of the desktop is Simurvan's,
  recoloured by roles grown in Simurvan's OKLCH derivation. The only words
  of elsewhere anyone sees are the section label and each theme's source
  line and credits. Tests hold the order and the default.
- **No dependence on the registry.** An installed theme is a whole local
  Simurvan theme; if the registry, its address or its format goes, it
  keeps working. A catalog or palette of another version is refused whole
  with a typed error. Every file is checked here (kind, size, link,
  path, the commit by git), never trusted to the registry's own checks.
- **A weekly contract check.** `.github/workflows/theme-catalog-contract.yml`
  (scheduled, never blocking a pull request) runs
  `tests/ci/theme-catalog-contract.py`: it reads the address from
  `import/source.rs`, fetches the live catalog and a few sample themes'
  file lists, holds them to the schema above, and opens or updates one
  issue, "Theme catalog contract drifted", when they differ; it closes
  it when they agree again.
- **Licences.** A theme is fetched from its author's repository to the
  person's machine only; none is ever put in simurvan-themes or any
  package. Its licence file travels with it. The test fixtures hold only
  palettes of MIT-licensed themes with their notices, and invented ones
  (crates/simurvan-theme/tests/fixtures/import/README.md).

## Consequences

- 1,191 community themes can be worn on Simurvan, every one readable,
  none able to run anything or restyle the desktop.
- 557 themes have no JPEG still and arrive with their colours and
  preview only, worn on their base colour: Simurvan's pictures are JPEG
  and a theme's art is never converted. Taking PNG and WebP stills
  natively (the still, the lock screen's still and the wallpaper layer)
  is the open question for a later ADR. ADR 0421 answers it: PNG and
  WebP stills are taken as they are, so these themes bring their art.
- No imported theme wears the other desktop's name or wordmark (1a):
  207 files in 111 themes are left out by name, copies under other
  names by sum or likeness; 5 themes then arrive with their colours
  only.
- The registry's own picker ranks by installs it counts; Simurvan does
  not report installs, so its sorts are stars, newest and name.
- Series: this ADR lands with the reader and adapter (1); install and
  update (2), the catalog backend and the switcher's section (2, 4), and
  the menu's catalog (3) follow in their own pull requests.
