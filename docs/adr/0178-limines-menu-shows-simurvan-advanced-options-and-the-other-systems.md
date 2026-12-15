# 0178. Limine's menu shows Simurvan, Advanced options and the other systems

- Status: proposed (2026-12-15)
- Date: 2026-12-15
- Amends: [0021](0021-limine-bootloader.md) (the entry titles, which it had
  double as the Boot Loader Interface identifiers), [0023](0023-dual-boot-free-space-and-boot-look.md)
  decision 3 (the other systems' titles, `microsoft`, `other-<dir>`).
- Keeps: every boot variable's role (ADR 0021 decisions 5 and 6, ADR 0059
  decisions 8 and 9), the known-good config (ADR 0059), the admin's part
  (ADR 0131), the look (ADR 0176) and the ISO's menu (ADR 0026).

## Context

When Limine's menu shows (a key held at start, or another system beside
Simurvan, ADR 0023), it listed six or seven lines of identifiers:
`simurvan`, `simurvan-previous-a`, `simurvan-previous-b`, `simurvan-trial`,
`simurvan-fallback-initramfs`, `microsoft`. Saman asked (2026-12-15) for a
menu that is calm and readable for everyone: Simurvan, which Enter boots;
an *Advanced options* that opens on Enter; Microsoft's system and any
other system by a name people know.

The titles were identifiers on purpose: Limine 12.11.1 names an entry in
the Boot Loader Interface variables by an identifier it derives from the
entry's path (`bli_entry_base_id`, common/menu.c:1093-1128: the escaped
path, `/` to `.`, every byte outside `[A-Za-z0-9+_.@-]` to `-`), and
Simurvan writes and reads those variables: `LoaderEntryDefault` (the
fallback slot during an update and after a failed trial), `LoaderEntryOneShot`
(a new kernel's trial), `LoaderEntrySelected` and `LoaderEntries` (the
boot check's verdict and its proof that the trial was offered). With a
plain identifier as the title, the identifier was the title. Limine finds
an entry by that identifier or by its path, expanding the directories on
the way (`find_entry_by_bli_id_or_path`), and accepts any title but for
an escape of `/`, `\` and `#` in its path.

## Decision

1. **The menu.** Simurvan's config lists `Simurvan` (the current kernel),
   then the directory `Advanced options`, collapsed (no `+`: Limine draws
   `[+]` before it, and Enter opens it), holding `Previous kernel (A)`,
   `Previous kernel (B)`, `New kernel (trial)` and, when there is one,
   `All drivers (fallback)`; then the other systems. The directory's
   comment says *Earlier kernels and other ways to start Simurvan*; each
   entry keeps its comment. No `default_entry`: with nothing set, entry 1,
   `Simurvan`, boots (a directory is never entry 1). The words are plain
   English: "kernel" over "version", since a slot starts the current
   system with the kernel from before an update, not the system from
   before it (that is `simurvan rollback`); "All drivers" over "Safe
   mode", since the fallback initramfs carries every driver and changes
   nothing else.
2. **Other systems by name.** Microsoft's boot manager is shown by the
   name of its system, the constant `limine::MICROSOFT_TITLE` (Saman,
   2026-12-15). A loader directory under `/EFI` is the directory's own
   name with a capital first letter and `_` a space (a distribution names
   its directory after itself), but for the few loaders spelled otherwise
   (`arch` is `Arch Linux`, `grub` `GRUB`, `refind` `rEFInd`, `systemd`
   `systemd-boot`), else `Other system`; no table of distribution names
   is kept. A second one gets ` (2)`. A title is one line of printable ASCII, at most
   64 characters, starting with a letter or digit, without `/`, `\` or
   `#`, never `Advanced options` (`menu_title_ok`).
3. **Title and identifier apart, typed.** `limine::Own` names Simurvan's
   five entries; `Own::title()` is what the menu shows and `Own::id(layout)`
   what the variables carry: in the menu, Limine's identifier of the path
   (`Advanced-options.Previous-kernel--A-`, `Advanced-options.New-kernel--trial-`,
   `Simurvan`; `limine::bli_id` derives it as Limine does, and a test holds
   each written-out identifier to it). `Entry` holds an `Own`, not a title.
4. **Two layouts, and when a config changes from one to the other.**
   `Layout::Flat` is the config before this ADR (each title its own
   identifier); `Layout::Menu` is decision 1. Limine finds an entry only by
   its own layout's identifier: a variable naming `simurvan-previous-a`
   in the menu names nothing, so Limine starts entry 1, the current kernel,
   even while the fallback must start (the OVMF probe proves it). So a
   write of `CONFIG` takes the menu only while nothing names an entry
   (`names_an_entry`: no `LoaderEntryDefault` or `LoaderEntryOneShot`
   naming one of Simurvan's entries in either layout, or unreadable; no
   `armed` or `trial` marker); otherwise it keeps the layout on the disk.
   Everything that sets a variable sets the identifier of the config as
   it is (`Config::id`): `arm`, `disarm`, the trial's one-shot set again,
   the move from systemd-boot. Everything that reads one reads both
   layouts (`Own::from_id`): the default slot, the trial's verdict, the
   proof it was offered, the markers.
5. **Moving installed systems.** The boot check, after the kernel's
   verdict and the known-good config, writes a flat config again in the
   menu when nothing names an entry (`settle_menu`, under the update
   lock, never while a finished rollback waits for the restart); a failure
   leaves the flat config, which boots, and the next boot tries again.
   `simurvan boot config` and every other write in a quiet moment move it
   too. On a machine that waits for a trial, or whose default is the slot
   after a failed one, the flat config stays until a trial is blessed.
6. **What stays flat.** The removable path's known-good config (ADR 0059)
   has one entry and no menu (`timeout: 0`): it stays flat, so a boot
   through it is named as before. A config written for another root (a
   rollback, ADR 0131 d9) is flat: a restored system from before this ADR
   reads only flat entries, and its updates would otherwise refuse; a
   restored system that knows the menu gets it from its own boot check.
   The `armed` and `known-good-pending` markers name the slot by its flat
   identifier, as every version reads it.
7. **Simurvan's directory is Simurvan's.** A config with both layouts'
   entries is refused (which one the variables name cannot be told); an
   entry of someone else's inside `Advanced options`, or a sub-entry below
   one of Simurvan's, is refused with where to put it
   (`/etc/simurvan/boot/limine.d/`). `/+Advanced options` (opened by hand)
   still reads as Simurvan's directory and is written collapsed.
8. **The ISO's menu is unchanged.** It has two entries, `Simurvan` and
   `Simurvan, with a screen reader`, both readable already, and shows only
   when a key is pressed in its first second; the screen reader is not put
   behind a directory a blind person would have to find.

9. **The one name of another system in the tree.** The tree names no
   other operating system (`tests/no_foreign_os_names_test.sh`). This ADR
   makes one exception, at Saman's decision: the single line
   `pub const MICROSOFT_TITLE: …` in `crates/simurvan-system/src/limine.rs`
   holds the title, and the test allows exactly that line, so prose,
   tests and scripts refer to it as Microsoft's system or by the
   constant (the dual-boot E2E reads the title from the entry above
   `comment: Microsoft Boot Manager`).

## Consequences

- The menu shows three lines on a machine with Microsoft's system:
  Simurvan, `[+] Advanced options`, then `MICROSOFT_TITLE`. During an update or a trial, Limine opens
  the directory itself to select the entry a variable names, so the menu
  shows what is about to boot.
- The identifiers in the variables are longer and not meant for people;
  what Simurvan says names the entry by its title (`New kernel (trial)`),
  and doctor says when `LoaderEntryDefault` holds the other layout's
  identifier.
- An admin's own `bootctl set-default microsoft` names nothing once the
  next look at the other systems (`simurvan boot config`) calls it
  `MICROSOFT_TITLE`; it is set again by the new title.
- `tests/limine/probe.sh` boots the menu's shape on OVMF: entry 1 is
  `Simurvan`, not the directory; `LoaderEntries` lists the children by
  path; a default and a one-shot naming an entry inside the directory
  boot it and `LoaderEntrySelected` names it so; a flat identifier boots
  entry 1. ISO, dual-boot and migration E2E read the menu's identifiers.

## Rollback

Write `Layout::Flat` everywhere (`layout_to_write` returning `Flat`) and
the system titles back to `microsoft` and `other-<dir>`: every config is
written flat again at its next quiet write, and the variables follow.
