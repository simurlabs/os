# ADR 0366: AI in Install, and the vendor lane

- Status: proposed (2026-12-29)
- Date: 2026-12-29
- Builds on: ADR 0234 (the Install section's list), ADR 0312 (the menu starts no program on open), ADR 0362 (Packages, yay for the terminal only), ADR 0365 (one-colour marks, Games after a gap), ADR 0043 ([simurvan-nonfree])
- Changes: `apps.json` (the AI section with `tabs`; an app's `tab` and `vendor`), `simurvan apps list|add|remove` (vendor apps), `crates/simurvan-cli/src/vendor.rs` (new), the Install page (the tab strip; Left and Right step through tabs), `shell/assets/marks/` (eight Simple Icons marks, two glyphs), `Icons.js` (`sparkles`)

## Context

The third part of the Install rooms design Saman approved on 2026-12-29
at 02:49: an **AI** section below the gap with Games and Packages, with
two tabs, **Terminal** (coding agents) and **Apps** (desktop apps), and a
**vendor lane** for apps whose licence lets a person download and use
them but not let anyone pass them on. Simurvan must never host or
redistribute such a file, and must still install it so that it is as
safe to add and as clean to remove as anything pacman installs.

Checked on 2026-12-29: Arch's repositories on the pinned snapshot
(2026/11/29) carry `openai-codex`, `gemini-cli`, `opencode`,
`opencode-desktop`, `qwen-code` and `ollama` (with `-cuda`, `-rocm`,
`-vulkan`). Claude Code (Anthropic's Commercial Terms), Claude Desktop
for Linux (beta, a .deb in Anthropic's apt pool), LM Studio (its own
terms, an AppImage), GitHub Copilot CLI (GitHub's licence, a tarball on
its releases) and Cursor CLI (Cursor's terms, a tarball) may not be
redistributed. Anthropic, GitHub and Cursor publish each file's SHA-256
(Claude Code's release manifest, the apt index, the release assets'
digests, Cursor's `.sha256`); LM Studio does not, so its pin is the
SHA-256 we read from the file on 2026-12-29.

## Decision

1. **AI after Games, two tabs.** `apps.json` gains the `ai` section with
   `tabs` (`terminal` "Terminal", `apps` "Apps"); every app of a section
   with tabs names its `tab`, and one in a section without tabs may not.
   The rail gains one row (406 px for its eleven). The tabs sit over the
   list in the menu's look: the open one a soft `raised` fill, nothing
   else lit, no line, no ring, no key hints. Left and Right step through
   the tabs before the next section (back from the right opens the last
   tab), so every tab is a key away; a click picks one too. Nothing runs
   when the page opens (ADR 0312): the list is the one `simurvan apps
   list --json` already gives.
2. **Arch first.** Codex (`openai-codex`), Gemini CLI, opencode, Qwen
   Code, Ollama and OpenCode Desktop are Arch's own packages, installed
   through `simurvan update --add` like every other app.
3. **The vendor lane.** An app's `vendor` recipe pins the vendor's
   version, its licence as pacman records it (always `LicenseRef-`: a
   free licence is built into [simurvan] instead, never this lane), its
   page, the kind of file (`binary`, `tar`, `deb`, `appimage`) and, per
   arch, the vendor's own https URL and SHA-256. `simurvan apps add`:
   - installs the app's `packages` first (LM Studio's `squashfs-tools`),
     through the update as before;
   - then, under the update lock (as `apps remove`), in
     `/var/cache/simurvan/vendor/<id>/` (root's, mode 0711), downloads
     the file **as a user ID of its own** (`setpriv --no-new-privs`; picked
     at random from the range systemd's user ID ranges leave unused,
     1879048192–2147483646, and given only when no account, group,
     subordinate ID range (`/etc/subuid`, `/etc/subgid`; a `subid:`
     plugin in nsswitch.conf, which could delegate it unseen, stops the
     install) or process has it; the update lock keeps it the install's alone, so no other service, as `nobody` would be, can
     touch the files while they are made; curl https only,
     redirects too, `-q` so no curlrc is read, at most the pinned size
     plus a quarter and 16 MiB, ended by a server that sends under 1 KB/s
     for 60 s but with no total limit, since the update lock is held), copies it into a file of root's, mode
     0600 until checked (opened with `O_NOFOLLOW`: a link or anything but
     a plain file left there is refused, so root never reads another
     file; nothing that account holds open can change what is checked) and **refuses it unless its
     SHA-256 is the pinned one**, before anything is unpacked: "the file
     … is not the one Simurvan pinned for version …, so it was refused
     and nothing was installed";
   - unpacks it **as that user ID**, which writes only into the app's
     own folder (a .deb: the tree its files go to): a binary copied, a tarball and a .deb
     with bsdtar (which refuses absolute and `..` paths), an AppImage
     with `unsquashfs` at the offset where its squashfs starts (read from
     its ELF header, `hsqs` checked). **Nothing from the file ever runs**:
     the AppImage is never started, a .deb's maintainer scripts (Claude
     Desktop's writes an apt source and an AppArmor profile) never run;
   - takes the files back once that account's programs have ended,
     refuses any file outside `/opt/simurvan-vendor/<id>/` (but a .deb's),
     gives every file a system package's mode whatever root's umask was
     (everyone reads what the owner reads and runs what the owner runs,
     only the owner writes; the folders root makes are 0755), takes
     set-user-ID and set-group-ID bits off (Electron's sandbox works through user
     namespaces, as Heroic's does, ADR 0365), follows every link as the
     kernel would through the links it meets (40 hops at most) and
     refuses one that leads out of the app: out of
     `/opt/simurvan-vendor/<id>/`, or for a .deb to a file the package
     lacks; keeps a .deb's files to a desktop app's places (`/opt`,
     `/usr/bin`, only its own `/usr/lib/<id>/` (a file straight in
     `/usr/lib` is on the loader's path and every other folder there is
     read by something else: PAM, GTK, systemd, the initramfs),
     `/usr/share/applications`, `icons`, `pixmaps`, `doc`, `metainfo`;
     the packager's lintian files dropped; anything else refused);
   - places every other kind's files in `/opt/simurvan-vendor/<id>/`,
     with `/usr/bin` links for the commands the recipe names and, for an
     AppImage, its own desktop entry pointed at that command and icon;
   - writes `.PKGINFO` (`simurvan-vendor-<id>`, the vendor's version,
     its `LicenseRef-`, the recipe's runtime `depends`) and packs the
     files as root's with bsdtar, without extended attributes, ACLs or
     flags (no file capabilities reach pacman), then `pacman -U`. pacman brings the
     `depends` as dependencies and owns every file, so conflicts are
     refused by pacman and `simurvan apps remove` (`pacman -Rns`) takes
     the app and what only it needed.
   The work folder is removed whatever happened. An app is offered on an
   arch only where its vendor ships a file for it.
4. **The first recipes:** Claude Code 2.1.352 (binary, `claude`), Copilot
   CLI 1.0.129 (tar, `copilot`), Cursor CLI 2026.12.23-045d656 (tar,
   `cursor-agent`), Claude 20.3155.2 (deb, `claude-desktop`, its GTK,
   NSS, secret-store, bubblewrap and socat dependencies), LM Studio
   0.4.32-3 (AppImage, `lm-studio`), each for x86_64 and aarch64.
5. **Marks (ADR 0365's rule).** Simple Icons 16.42.0 marks with no
   licence of their own: Claude Code, Claude, Google Gemini (Gemini CLI),
   OpenCode (opencode, OpenCode Desktop), Qwen, Cursor, LM Studio,
   Ollama. OpenAI's mark is not in 16.42.0, so Codex takes a glyph drawn
   here (a prompt in a frame); GitHub Copilot's mark carries MIT in
   Simple Icons, so Copilot CLI takes a drawn glyph (goggles). The AI
   section's rail icon is Lucide's `sparkles`.
6. **Left out, for now.**
   - **DuckStation** (Games › Emulators): its licence is CC BY-NC-ND 4.0
     with files under PolyForm Strict 1.0.0, which "may not be
     distributed or redistributed … whether modified, unmodified or
     repackaged", and its notice counts automated patching scripts too.
     Making a package of it on the machine from a recipe of ours is too
     close to that line, so it is not offered.
   - **Crush**: FSL-1.1, a licence question still open (the proposal).
   - **Aider, Goose, openclaw, Jan, Alpaca, Open WebUI, Cherry Studio,
     Newelle**: free software that needs a recipe of ours in [simurvan]
     (pinned by tag and SHA-256, ADR 0236); each comes in its own pull
     request, never through the vendor lane.
   - Ollama's GPU builds: `ollama` alone for now; choosing `-cuda`,
     `-rocm` or `-vulkan` from the hardware table is next.

## Consequences

- No vendor file is ever on our servers, in [simurvan] or in
  [simurvan-nonfree]; `tests/install_ai_test.sh` holds that no vendor app
  is a recipe of `packaging/` or in `repo.conf`.
- A vendor changing its file without a new version breaks the checksum:
  the add is refused with the reason, nothing is installed, and the
  recipe needs a bump (a pull request, like any pin).
- A vendor app's update is a new recipe: `simurvan update` leaves a
  package that is in no repository alone, and `simurvan apps add` of the
  same app installs the newer pinned version over it. Offering that on
  the page is follow-up work.
- `pacman -U` takes the made package as any local file
  (`LocalFileSigLevel`, Arch's default `Optional`). A package made on
  the machine cannot be signed, so on a machine set to `Required`
  (`pacman-conf LocalFileSigLevel` says `Required`/`PackageRequired`) the
  add is refused before the download, saying so and how to allow it; the
  lane never weakens pacman's setting itself. When pacman-conf cannot say,
  pacman decides, and its refusal is named as such.
- The download, the unpacking and the packing need room in `/var/cache`
  for the checked download, the unpacked tree and the uncompressed
  package archive at once (they are removed after `pacman -U` returns);
  the peak is their sum, not yet measured for the pinned files.

## Tests

- `crates/simurvan-cli/src/vendor_tests.rs`: a recipe's rules (https,
  64-hex SHA-256, `LicenseRef-`, arch, version, commands inside the app);
  a file that is not the pinned one is refused with both checksums before
  anything is unpacked, the work folder gone; the pinned file becomes
  `simurvan-vendor-<id>` with its `.PKGINFO`, its `/usr/bin` link, the
  download and unpacking as a user ID of their own and packing and `pacman -U` as root,
  in that order; an AppImage's offset; set-user-ID bits off, a .deb kept
  to a desktop app's places, links refused that climb out; an AppImage's
  desktop entry.
- `crates/simurvan-cli/src/apps.rs`: AI's tabs and apps, which come by
  the lane, the plan (packages first, then the file), installed only with
  its made package, removed with it, offered only where the vendor ships.
- `tests/install_ai_test.sh`: the list, the recipes, the lane's code
  rules, the tab strip's look and keys, the marks, what is left out.
