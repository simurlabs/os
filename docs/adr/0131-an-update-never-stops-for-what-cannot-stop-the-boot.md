# 0131. An update never stops for what cannot stop the boot, and the boot menu has a part that is the admin's

- Status: proposed (2026-12-13)
- Date: 2026-12-13
- Audit fixes SY-8 (medium). Builds on [0021](0021-limine-bootloader.md) (Limine, `LoaderEntryDefault` decides what boots), [0023](0023-dual-boot-free-space-and-boot-look.md) (other systems after Simurvan's entries), [0029](0029-machine-state-converges.md) (the machine's state facts, converged inside the update's snapshot pair) and [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) (the fallback image). Leaves 0006, 0021, 0059 and 0092–0103 as they are: the snapshot pair, its undo, the known-good config and the trial boot do not change.

## Context

Two things stopped every `simurvan update`, security updates included, for
as long as they lasted (audit SY-8):

1. **A fact that does not converge.** `state::converge` returned an error
   when any fact still differed after it was applied, and the update took
   any converge error as a reason to undo. A weekly TRIM timer that cannot
   be enabled, or a fallback image that does not build (a full EFI
   partition, a hook outside Simurvan pulling in a module), undid every
   update forever. The only escape was turning snapshots off.
2. **A hand-edited `limine.conf`.** `Config::parse` accepted exactly what
   `Config::render` writes. `check_boot` and every fact that touches the
   menu read the config, so an admin's `verbose: yes`, a `graphics:` line,
   another wallpaper, a menu entry of their own (a kernel with a hash
   suffix, `path: boot():/vmlinuz-linux-lts#…`) or a typo stopped the
   update before its snapshot.

How comparable systems draw these lines (sources in the research notes
of the pull request):

| System | Admin's boot configuration | After-update failures |
|---|---|---|
| UAPI Boot Loader Specification / systemd `kernel-install` | One drop-in file per entry in `$BOOT/loader/entries/`; a tool knows its own by an entry token and removes only those; the command line template is `/etc/kernel/cmdline`. Nothing free-form is ever rewritten. | A plugin exits 0 or 77; anything else fails the whole run. No warn tier. |
| grubby on BLS (rpm-based) | The same snippets; `grubby --args` edits the `options` key of each and the template for later kernels: structured edits. | rpm: a `%pre` failure blocks that package; a `%post` failure is reported in the result, and the transaction is not undone. |
| snapper, grub2 snapshot plugin, transactional-update, sdbootutil | GRUB is generated; hand entries go in `/etc/grub.d/40_custom`; snapshot entries live in a separate generated file, so snapshot sync never touches the admin's. sdbootutil keeps kernel-install from deleting snapshot entries and reference-counts kernels. | transactional-update is all or nothing: any error deletes the new snapshot (exit 1); exit 2 is "updated, but applying live failed", a softer tier. |
| Declarative system configuration (`switch-to-configuration`) | Declarative: `boot.loader.*.extraEntries`, `extraFiles`, tracked so stale ones are removed. | `switch-to-configuration` writes the boot loader first; later unit failures are a warning and exit 4; the generation stays the default. |
| update-grub with dpkg and ucf | `/etc/default/grub` plus `/etc/default/grub.d/*.cfg`, custom entries in `/etc/grub.d/40_custom`; `grub.cfg` is generated ("DO NOT EDIT"); ucf keeps admin edits of generated files by the hash of the last version it wrote. | A failed `postinst` leaves the package half-configured until `dpkg --configure -a` finishes it; `-noawait` triggers are for what is not crucial. |

Two things come out of it. Failures before the commit point block; after
it, every one of them reports and none undoes (rpm, pacman, switch-to-configuration, dpkg).
And the cleanest systems never parse the admin's free text: they give the
admin a file the tool never writes and know their own artifacts by a
token. Limine has no include directive (its `CONFIG.md`), so the only true
drop-in is a config rendered from inputs, as grub-mkconfig renders
`grub.d`.

Facts about Limine that shape the design (`CONFIG.md`, `common/lib/config.c`):
comments are only whole lines starting `#`, so a `#` inside a value is part
of it (hash suffixes, `\#` in titles); an option nobody looks up is ignored;
for a repeated single-valued option the first line wins; a global option
after the first entry is ignored without a word; macros (`${NAME}=value`)
are text substitution and an undefined one becomes empty; a config
checksum enrolled in the binary (`limine enroll-config`) makes any changed
byte a panic; the loader strips CR and the spaces around a line, the file
keeps them. And `limine.conf` lives on the FAT EFI partition, in no
snapshot.

## Decision

### Facts: critical by consequence, the rest skipped as a no-op

1. A state fact is **critical** when leaving it as it is can stop the next
   boot or leave required hardware unusable: `display` (the display
   fallback), `modprobe` and `services` (a hardware row's module lines and
   services), and `cmdline` while a hardware row's kernel parameter is
   missing from an entry. These still undo the whole update when they
   cannot be made true, as before. The rest of the boot path is checked
   before the update starts, whoever changed it: a Limine binary with an
   enrolled config checksum and a `simurvan` entry without `root=` stop the
   update before its snapshot (`check_boot`), the kernel and initramfs of
   every Simurvan entry are checked by the health check as before, and no
   write of Simurvan's takes `root=` out of the entry every boot starts.
2. Every other fact is **not critical**: `cmdline` with only Simurvan's
   own parameters (`fbcon=nodefer`, `initramfs_async=0`, the console
   colour) missing, `fstrim`, `fallback`. The next boot starts all the
   same without them.
3. `state::converge` applies the critical facts first, then the others.
   Before a fact that is not critical is applied, the files it may change
   are kept (the config with Simurvan's record of it and the adopted
   edit, the timer's link, the preset, the staged image); when it fails
   they are put back byte for byte, so a skipped fact is a no-op, never
   half applied. Putting them back failing is an error like a critical
   fact's. A fact applied without an error that still differs is skipped
   as it is (what was applied passed its own checks).
4. Everything stays inside the update's snapshot pair, health check and
   undo, as ADR 0029 has it. The research proposed applying non-critical
   facts after the update is committed; inside the pair is safer here: a
   fact applied after the commit would be outside the undo and outside the
   post snapshot. Ordering critical facts first and never letting a
   non-critical failure become a reason to undo gives the same guarantee.
5. **The fallback image is built beside the one in use**
   (`initramfs-linux-fallback.img.simurvan-new`), read back as the next
   boot would read it (`lsinitcpio`: no other GPU's drivers, the modules of
   the kernel it boots with) and only then renamed over it; mkinitcpio
   writes its output in place, so a cut build would otherwise leave the
   entry a broken image. A build needs room for a whole second image; with
   less the fact is `Blocked` (decision 18): the update says it as a
   warning with how much to free, builds nothing and goes on.
6. **A skipped fact never leaves an entry pairing a kernel with an
   initramfs it cannot boot.** When the fallback fails and the image of the
   fallback entry is gone, cannot be read, or carries another kernel's
   modules (a kernel upgrade whose own build of it failed), the entry goes
   off the menu until the image is built again, and so it does when the
   fact is blocked for lack of room; the undo still has the config from
   before, entry and all. The image is checked against the
   kernel at every update too, so a stale one is rebuilt.
7. **Skipped facts are written down** in
   `/var/lib/simurvan/update/pending-facts` (the update's directory, out of
   every snapper comparison, so an undo does not forget it): the fact, how
   many times in a row it failed, when, and the last error. Every update
   tries every differing fact again; `simurvan-state-retry.service`
   (`simurvan update --retry-pending`, after `boot-complete.target`, at low
   priority, only while the record exists) tries at boot once the wait since
   the last failure is over: 15 minutes, doubling, at most a day.
   `simurvan state` and `simurvan doctor` name each one with its last
   error; after three failures doctor's `state` check fails instead of
   warning. A fact that holds again leaves the record. This is dpkg's
   half-configured state and `dpkg --configure -a`, with a backoff.
8. **An update kept with a fact skipped exits 4** ("done and kept, part of
   it tried again later", docs/CLI.md), never 0, as `switch-to-configuration` exits 4 and
   transactional-update 2; it says "N item(s) … left as they were; none of
   them stops the next boot". The display fallback, whose fact is critical,
   counts exit 4 as applied.

Considered and not taken: letting a critical fact that was already
unconverged before the update stop blocking. A kernel change can turn a
tolerated difference (a display module) into a black screen, so critical
stays blocking; doctor names the exact fix so the block is short.

### The boot menu: Simurvan's part, the admin's part

9. **The admin's intent is a drop-in directory Simurvan never writes but
   one file of:** `/etc/simurvan/boot/limine.d/*.conf`, in Limine's own
   syntax, in name order, a later file overriding an option of an earlier
   one (as `/etc/default/grub.d`). Global lines up to a file's first entry,
   entries after it. `/etc` is in the snapshot pair, so the admin's part
   rolls back with the system it belongs to; the EFI partition is in no
   snapshot. Every write of `limine.conf` renders it from Simurvan's model
   and these files.
10. **The rendered file:** a header saying where the admin's part lives;
    Simurvan's global options, where an option the admin sets replaces
    Simurvan's line (one line per single-valued option, since Limine reads
    the first; `wallpaper` may repeat), marked on the line before with
    `# simurvan:admin-owned <option>; Simurvan's value: <v>` so taking it
    back needs nothing but the file; the admin's other global lines (macros,
    comments, options) verbatim; `# simurvan:begin` … `# simurvan:end`
    around Simurvan's entries (and the other systems it found, ADR 0023);
    then the admin's own entries verbatim. The marks are whole-line
    comments, which the menu never shows. Every global line comes before
    the first entry.
11. **A hand edit of `limine.conf` is kept, never lost and never stops an
    update.** Simurvan records a hash of the text it last wrote
    (`/boot/simurvan/limine-conf.written`, beside the config, in no
    snapshot, as ucf keeps its hash file). A config that does not match it
    was edited: the next write first parses it with a tolerant parser that
    keeps every line it does not own, verbatim (CR, non-ASCII text and an
    inline `#` included), and moves what the admin's own drop-ins do not
    already say into `90-edited-in-limine-conf.conf`, saying what it kept.
    A global option the admin put inside an entry (where Limine ignores
    it) is moved above the entries and said; doctor says it before.
    `simurvan boot config` does this on demand. A config from before this
    ADR (no hash) counts as edited unless it is exactly what Simurvan would
    write, so what an admin added there is kept.
12. **`simurvan boot reset <option>`** takes the option's lines out of every
    drop-in and writes the config again, so Simurvan's value (or Limine's
    default) applies.
13. **Still refused, anywhere:** `default_entry` and `remember_last_entry`
    (ADR 0021: the `LoaderEntryDefault` EFI variable decides what boots, by
    the entry's title, so the update's fallback and the trial work and an
    admin entry never shifts the default; Limine reads that variable only
    while neither option is set), a sub-entry under one of Simurvan's
    entries, a Simurvan entry whose kernel or modules are not plain files on
    the EFI partition, a drop-in line passing for Simurvan's marks.
14. **The admin's entries are never rewritten, never snapshot-synced and
    never deleted.** Simurvan's own are known by their titles (its entry
    token), whatever their position. Doctor's `boot-menu` check warns about
    what of the admin's part does nothing or will break: an edit not kept
    yet, an option set twice (the second is ignored), a global inside an
    entry, a macro used but never defined, an entry whose file is not on the
    EFI partition, and an entry that starts a file in one of Simurvan's
    slots, which every update replaces.
15. **Writing:** the text is re-parsed and must read back as the model
    before it is written; just before the rename the file on disk is read
    again and, when someone saved it meanwhile, nothing is written over it
    (`Busy`; run again and the save is kept); the previous config stays as
    `limine.conf.prev` (the name ADR 0021 already gave it); the hash is
    recorded only after the rename. A Limine binary with an enrolled config
    checksum makes every write refuse, naming the binary: enrolling the new
    checksum would change the binary and break its Secure Boot signature,
    and Simurvan holds no key to sign it again, so the admin who enrolled it
    decides. Simurvan's own lines use no macro.

### Decided by the maintainer (2026-12-13)

Four choices the research left open, decided by Saman Shirdel on
2026-12-13, each with its reason and the way forward:

16. **An enrolled config checksum: refuse, never re-enroll.** When a
    Limine binary on the EFI partition has a config checksum enrolled
    (any digit of its slot not `0`, as Limine's own `hash_enrolled_empty`
    reads it, BLAKE2b or BLAKE3), every write of `limine.conf` refuses
    before anything changes, and so does `simurvan update` before its
    snapshot. *Why:* `limine enroll-config` writes the checksum into the
    binary, which breaks the binary's Secure Boot signature, and Simurvan
    has no key to sign it again; a write without it would stop the next
    boot at Limine's checksum panic. The refusal names the binary and
    says what to do: put back Limine's binary without a checksum
    (`sudo cp /usr/share/limine/<loader> /boot/<binary>`, signed again
    first where the firmware checks the admin's own key) and run the
    command again. *Forward:* once Simurvan has its own Secure Boot
    signing key (the planned signing work), re-enrolling the checksum and
    signing the binary again becomes possible; that would supersede this
    decision through a new ADR.
17. **The admin's entries: a doctor warning only.** Doctor's `boot-menu`
    check warns when an entry of the admin's names a file that is not on
    the EFI partition or one in a Simurvan slot, which every update
    replaces (decision 14). Simurvan does not keep files for it and does
    not refuse an update for it. *Why:* the admin's entries are theirs
    and never rewritten; predicting which package removal takes a file
    away needs pacman's file lists at update time, more than SY-8 needs.
    *Forward:* a prediction of package removals (warn before the
    transaction, or keep the file) can come later through a new ADR.
18. **No room for a second fallback image: blocked, with a warning.**
    When the EFI partition has no room to build the fallback image beside
    the one in use (decision 5), the fact is `Blocked`, not skipped:
    nothing is built, the update says it as a warning with how much to
    free and how to see what takes the room, doctor's `state` check warns
    the same, and the first update that finds the room builds it. A
    fallback entry whose image no longer fits the kernel goes off the menu
    meanwhile (decision 6). *Why:* a build that cannot fit would only fail
    or fill the partition the next boot needs; being blocked is a state of
    the machine, not a failure to retry at every boot.
19. **`timeout: 0` with `quiet: yes` is not refused.** An admin may hide
    the menu. *Why:* the update's own recovery does not wait for the menu:
    the undo and the trial boot (ADR 0021, 0092–0103) choose the entry
    through `LoaderEntryDefault`, not a key press; and refusing a value
    Limine accepts would be one more way an admin's choice stops an
    update, which is what SY-8 removes. The admin who hides the menu
    gives up choosing an entry by hand at boot, and that is theirs to
    decide. *Forward:* if a later recovery path does need the menu shown,
    its ADR revisits this.

## Consequences

- A cosmetic boot preference, a menu entry of the admin's or a fact that
  cannot stop the boot no longer freezes a machine on old packages.
- Exit 4 is new: a script that checked `simurvan update` for 0 now sees 4
  when something was skipped. `SuccessExitStatus=4` in the retry unit; the
  display fallback treats it as applied.
- The fallback image needs room for two images while it is rebuilt, and a
  stale image (another kernel's) is now rebuilt.
- `limine.conf` gains a header, three kinds of marks and the admin's part;
  the known-good config on the removable path carries the same header and
  marks.
- Free-form parsing remains as the safety net, as in the Limine-native
  tools that compare; the drop-in is the way the admin is told to use.
- Not done: Simurvan does not re-enroll a config checksum (point 15,
  decision 16; a new ADR once Simurvan signs its own binaries), and doctor
  warns about an admin entry's missing or slot file rather than predicting
  which package removal would take it (decision 17; a new ADR may add it).
