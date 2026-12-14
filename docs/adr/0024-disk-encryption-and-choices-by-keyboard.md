# 0024. Disk encryption, and every choice in the installer picked from a list

- Status: accepted (2026-11-30, Saman); decision 2's hardware clock in UTC superseded by [0062](0062-the-hardware-clock-follows-the-other-system.md) (local time when a system that keeps local time is found)
- Date: 2026-11-30
- Amends: [0022](0022-native-installer.md) (decision 3: the screens; the *You* fields), [0023](0023-dual-boot-free-space-and-boot-look.md) (the *Where* choice gains encryption)

## Context
Saman asked (2026-11-30, after ADR 0023): a disk encryption step; every
choice in the install made from a list with the arrow keys, like the disk,
everything by keyboard; a region list with search, where typing *Iran*
(or any other country) finds it, because the clock and the rest follow the
country; typing only for what has to be typed (name, passwords).

What exists (read from the code at 3f7de3a): *You* has six typed fields;
time zone (`UTC`) and keyboard (`us`) are typed names checked against
`/usr/share/zoneinfo` and a pattern. No encryption: the root partition is
plain btrfs; the kernels, microcode and initramfs live on the FAT ESP
(Limine reads FAT, not btrfs or LUKS; ADR 0021). The initramfs is
mkinitcpio's default, systemd-based (`base systemd autodetect microcode
modconf kms keyboard sd-vconsole block filesystems fsck`), regenerated with
`mkinitcpio -P`. The installer already keeps the user's password out of
command lines (a 0600 file on the live system's RAM, removed after).

## Decision
1. **Choices are lists.** Every choice is a list moved through with ↑ ↓
   (Page Up/Down, Home/End) and taken with Enter; Esc goes back. Typing is
   kept for what only the person can type: their name, the user name
   (suggested from the name), the computer name (suggested, editable), the
   password and the encryption passphrase.
2. **Region and time zone: one searchable list.** Built on the live ISO
   from tzdata's own tables (`iso3166.tab` for country names,
   `zone1970.tab` for each country's zones): one row per country and zone,
   *Iran — Tehran (Asia/Tehran)*, *United States — New York
   (America/New_York)*, plus *UTC*. Typing filters it as you type, matching
   the country name, its two-letter code, the city or the zone, ignoring
   case and accents; ↑ ↓ and Enter pick. The chosen zone sets
   `/etc/localtime`, and the hardware clock stays in UTC (the other system's clock
   in local time is left to that system, ADR 0023).
3. **Keyboard: a searchable list** of the console keymaps on the ISO
   (`/usr/share/kbd/keymaps`), each shown by its name with the common
   layouts first (*us*, *ir* where present, *de*, *fr*, *uk*...). The
   choice is written to `vconsole.conf` before the initramfs is built, so
   the encryption passphrase is typed with that layout at boot.
4. **Disk encryption, offered on *Where***, after the disk and the way to
   install: *Encrypt Simurvan's partition* yes or no (no is preselected;
   the screen says that a lost passphrase means lost data). With yes:
   - the root partition is LUKS2 (`cryptsetup luksFormat --type luks2`,
     argon2id, its defaults), opened as `/dev/mapper/simurvan`, and btrfs
     with the same subvolumes goes inside; nothing else changes for
     updates, snapper and rollback (ADR 0006, 0008), which work inside it;
   - the ESP stays FAT and unencrypted (Limine cannot read LUKS): it holds
     only the kernels, microcode and initramfs, as today;
   - the passphrase is typed twice, must be at least 8 characters, and
     reaches cryptsetup through a 0600 key file in the live system's RAM,
     removed right after; never a command line or a log;
   - the initramfs gains `sd-encrypt` (after `block`), the kernel command
     line `rd.luks.name=<LUKS UUID>=simurvan root=/dev/mapper/simurvan`;
     the passphrase is asked by the Simurvan boot screen (ADR 0023
     decision 5), or the console when graphics are not up;
   - the trial boot and the fallback entries of ADR 0021 carry the same
     command line, so every entry can open the disk.
   Encryption of the ESP, TPM unlocking, recovery keys and Secure Boot are
   not part of this decision and not claimed.
5. ***Look again*** lists the encryption choice and, for a free-space
   install, every partition that is kept.

## Consequences
- The *You* screen splits in two: *You* (name, user name, password,
  computer name) and *Region* (time zone list, keyboard list).
- The unattended `--answers` file gains `FULLNAME`, `INSTALL=disk|free`,
  `ENCRYPT=yes|no` and `PASSPHRASE`; existing answer files keep working
  (no encryption, whole disk).
- Booting an encrypted install needs the passphrase every time; the ISO
  end-to-end test types it at the boot screen and checks that the root is
  `/dev/mapper/simurvan` on LUKS2 and that an update, its undo and a
  rollback still work.
- Doctor learns that the root may be on `dm-crypt` (the layout check reads
  the btrfs inside it).

## Rollback
Encryption is opt-in per install; a revert removes the choice, and
installed encrypted systems keep booting (the command line and the
initramfs are theirs). The lists can be reverted to typed fields without
touching installed systems.
