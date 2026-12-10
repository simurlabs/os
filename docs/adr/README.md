# Architecture Decision Records

One file per decision: context, decision, consequences. A decision is changed
by a new ADR that supersedes the old one, never by editing history.

Template: copy [0000-template.md](0000-template.md).

## Index

| ADR | Decision | Status |
| --- | --- | --- |
| [0001](0001-arch-linux-base.md) | Arch Linux as the base | accepted |
| [0002](0002-rust-core.md) | Rust for the core and CLI | accepted |
| [0003](0003-single-config-file.md) | One validated TOML file describes the machine | accepted |
| [0004](0004-own-package-repo.md) | Our own pacman repo with release channels | accepted; the pinning is done by date, see [0012](0012-dated-arch-snapshots.md); stable by promotion, see [0013](0013-stable-channel-by-promotion.md) |
| [0005](0005-hardware-scope.md) | Intel/AMD only until 1.0-beta | accepted; its Intel/AMD-only scope for graphics drivers superseded by [0042](0042-the-machine-says-what-it-needs.md) (NVIDIA by generation) |
| [0006](0006-snapshot-before-change.md) | Snapshot before every system change | accepted |
| [0007](0007-iso-installer-uses-archinstall.md) | The ISO installer drives archinstall | accepted; to be superseded by [0022](0022-native-installer.md) (own installer) when ROADMAP phase 1B is done |
| [0008](0008-rollback-by-subvolume-swap.md) | Undo updates in place; roll back by swapping the root subvolume | accepted |
| [0009](0009-update-journal.md) | An update journal, recovered at boot | accepted |
| [0010](0010-fallback-boot-entry.md) | Boot the kernel from before the update while an update runs | accepted; to be superseded by [0021](0021-limine-bootloader.md) (Limine) when ROADMAP phase 1A is done |
| [0011](0011-three-repositories.md) | Three repositories: source, packages, the user's config | proposed |
| [0012](0012-dated-arch-snapshots.md) | Arch from a dated snapshot, per channel | accepted; one date for all channels since [0013](0013-stable-channel-by-promotion.md) |
| [0013](0013-stable-channel-by-promotion.md) | The stable channel: a lock file, promoted bytes, a time gate | accepted |
| [0014](0014-graphical-login.md) | Graphical login: greetd and Simurvan's own greeter | accepted |
| [0015](0015-quickshell-built-for-the-snapshot.md) | Quickshell built for the snapshot's Qt | accepted |
| [0016](0016-aarch64-packages.md) | aarch64: a signed, dated copy of the install set, hosted on GitHub | accepted (2026-11-29; may be revised by a later ADR) |
| [0017](0017-aarch64-lock-and-publication.md) | aarch64: a lock file for the copy, and how it is published | accepted (2026-11-29) |
| [0018](0018-simurvan-on-aarch64.md) | `[simurvan]` on aarch64: build, channels and pacman.conf | accepted (2026-11-29) |
| [0019](0019-signature-missing-on-a-package-cache.md) | A signature missing on a package cache: fetch it again from the archive | accepted (2026-11-29; the build side in PR #26, the installer and `simurvan update` after it) |
| [0020](0020-second-repository-host.md) | A second host for the simurvan channels: Codeberg | accepted (2026-11-30; Saman created codeberg.org/simurlabs/pkgs and the `CODEBERG_TOKEN` secret) |
| [0021](0021-limine-bootloader.md) | Limine is Simurvan's boot loader | accepted (2026-11-30, Saman); implementation pending (ROADMAP phase 1A). Until every phase 1A item is ticked, installed systems keep systemd-boot and ADR 0010. |
| [0022](0022-native-installer.md) | Simurvan's own installer on the ISO | accepted (2026-11-30, Saman); implementation pending (ROADMAP phase 1B). Until every phase 1B item is ticked, the ISO keeps `simurvan-install` with archinstall (ADR 0007). |
| [0023](0023-dual-boot-free-space-and-boot-look.md) | Dual boot, installing into free space, and how Simurvan looks at boot | accepted (2026-11-30, Saman) |
| [0024](0024-disk-encryption-and-choices-by-keyboard.md) | Disk encryption, and every choice in the installer picked from a list | accepted (2026-11-30, Saman) |
| [0025](0025-trusted-medium-and-hardware-report.md) | A medium that proves itself, and a hardware report before the disk | accepted (2026-11-30, Saman) |
| [0026](0026-iso-boot-look.md) | The ISO starts as Simurvan: no menu, no Arch, the name in Libron | accepted (2026-12-01, Saman) |
| [0027](0027-image-install-rescue-and-verified-boot.md) | Next-generation ISO: image install, rescue medium, verified boot | accepted (2026-12-01, Saman: "choose what install really needs and do it"); decision 6 stays proposed until its probe passes |
| [0028](0028-one-home-for-simurvan-files.md) | One home for Simurvan's files, three layers, sectioned config | accepted |
| [0029](0029-machine-state-converges.md) | Machine state converges on every update | accepted (amended 2026-12-02: decision 3 as built) |
| [0030](0030-latin-first-keyboard.md) | The first keyboard layout always types Latin | accepted; decision 1 amended by 0078 |
| [0031](0031-firmware-boot-entry.md) | The firmware boot entry is matched by partition and read back | accepted; decision 4 superseded by [0058](0058-the-install-finishes-and-the-report-names-the-driver.md) (a refused entry beside another system is a note) |
| [0032](0032-trim-through-encryption.md) | TRIM passes through the encrypted root; no dm-crypt work queues on SSDs | accepted |
| [0033](0033-keyboard-before-unlock.md) | The keyboard's own modules in the initramfs | accepted |
| [0034](0034-boot-screen-holds-the-prompt.md) | The boot screen holds the passphrase prompt | accepted |
| [0035](0035-small-live-initramfs-and-own-gpu-fallback.md) | A small, fast live initramfs; a fallback image with this machine's GPU only | accepted |
| [0036](0036-client-software-rendering-and-draw-watchdogs.md) | Clients draw in software where the GPU cannot be shown; watchdogs for a screen that shows nothing | accepted |
| [0037](0037-fast-pull-request-builds-release-compression.md) | Pull request checks build a fast ISO; releases keep the small one | accepted |
| [0038](0038-own-hyprland-vmwgfx-handles.md) | Hyprland built by Simurvan, releasing vmwgfx's surface handles | accepted |
| [0039](0039-faster-install-measured-per-step.md) | A faster install, measured step by step | accepted |
| [0040](0040-one-night-from-boot-screen-to-login.md) | One night from the boot screen to the login screen | accepted |
| [0041](0041-the-boot-screen-hands-its-frame-on.md) | The boot screen hands its last frame on, to the desktop | proposed; its proof is in place as a measurement ([0048](0048-the-handoff-proven-before-it-is-built.md)); hops `retain`, `closefb`, `vt_graphics` built ([0049](0049-the-handoffs-first-hops.md)) |
| [0042](0042-the-machine-says-what-it-needs.md) | The machine says what it needs: a hardware table as data, matched against `/sys` | accepted (2026-12-04, Saman); H1 (the table, the matcher, `simurvan hardware plan`) done; installing the plan is H2, the per-boot check H3, more makers' rows H4; report wording amended by [0058](0058-the-install-finishes-and-the-report-names-the-driver.md) |
| [0043](0043-simurvan-nonfree.md) | [simurvan-nonfree]: proprietary drivers in their own repository, GitHub only | accepted (2026-12-04, Saman: option B); ADR 0042 H2d |
| [0044](0044-the-table-is-held-to-the-kernel.md) | The hardware table is held to the kernel; current hardware gets its rows | proposed (2026-12-04); ADR 0042 H2e |
| [0045](0045-driver-cache-on-the-iso.md) | The ISO carries the drivers; what does not fit installs at the first boot with a network | proposed (2026-12-04, Saman: option B); ADR 0042 H2c |
| [0046](0046-every-boot-looks-again.md) | Every boot looks at the hardware again, and doctor says how the devices work | proposed (2026-12-04); ADR 0042 H3 |
| [0047](0047-brand-hardware-rows.md) | Brand hardware: what the table adds for makers' machines, and what it refuses | proposed (2026-12-05); ADR 0042 H4 |
| [0048](0048-the-handoff-proven-before-it-is-built.md) | The handoff is proven by the screen before it is built: measured until every hop is, a check from then on | proposed (2026-12-05); ADR 0041 part 1 |
| [0049](0049-the-handoffs-first-hops.md) | The handoff's first hops: Plymouth leaves its frame, greetd keeps graphics mode | proposed (2026-12-05); ADR 0041 part 2 (`adopt`, `leave` and the units' order next) |
| [0050](0050-a-login-on-every-screen.md) | A login on every screen: software drawing said ahead, and a text login when the login screen cannot come up | proposed (2026-12-05); release step R2 part 1 (a later boot for a display left with no framebuffer, and GPUs below GLES 3.0, next) |
| [0051](0051-install-under-90-s.md) | The install under 90 s: the keyring beside the boot images, the image written at zstd level 1, a budget per runner CPU class | proposed (2026-12-06); release step R3 |
| [0052](0052-the-firmware-framebuffer-when-the-gpu-cannot.md) | The firmware's framebuffer from the next boot, when the GPU cannot give the login screen a picture | proposed (2026-12-06); release step R2 part 2 |
| [0053](0053-each-nvidia-gpus-driver-class-on-the-machine.md) | Each NVIDIA GPU's driver class, named on the running machine: one picker over the table, the machine report, doctor | proposed (2026-12-06); NVIDIA step N1 |
| [0054](0054-a-finished-install-is-never-free-space.md) | A finished install is never free space: the partitions say whether the install finished | proposed (2026-12-06); audit fix IC-01, IH-02 |
| [0055](0055-the-login-safety-net-trusts-nothing-of-the-greeter.md) | The login's safety net trusts nothing of the greeter's: root keeps its own directory | proposed (2026-12-06); audit fix SH-C1 |
| [0056](0056-a-text-login-gives-a-shell.md) | A text login gives a shell: nothing on tty1 starts the desktop that just failed | proposed (2026-12-06); audit fix SH-H1 |
| [0057](0057-a-failed-kernel-is-never-tried-twice.md) | A kernel whose trial failed is never tried again, and its verdict never waits on the Limine binary | proposed (2026-12-06); audit fix SYS-01, SYS-02 |
| [0058](0058-the-install-finishes-and-the-report-names-the-driver.md) | A refused boot entry never stops the install, and the hardware report names the NVIDIA driver the plan gives | accepted (2026-12-06, Saman); audit fix IM-01, IM-02; supersedes 0031 decision 4 |
| [0059](0059-the-removable-path-keeps-a-known-good-config.md) | The removable path keeps its own config, which only boots a kernel that booted | accepted (2026-12-06, Saman; decisions 9 and 10 2026-12-07); audit fix SYS-05; amends 0021, 0057 |
| [0060](0060-an-empty-machine-file-is-detections.md) | An empty machine-layer file is detection's, and every machine-layer write is synced | accepted (2026-12-07); audit fix CR-05; amends 0028 decision 2 |
| [0062](0062-the-hardware-clock-follows-windows.md) | Beside Windows the hardware clock keeps local time, and setting it never stops the install | accepted (2026-12-06, Saman); audit fix IM-03, IM-04; supersedes the hardware-clock sentence of 0024 decision 2, amends 0023 |
| [0064](0064-appearance-theme-is-the-theme.md) | `appearance.theme` in system.toml is the theme | accepted (2026-12-06, Saman); audit fix CR-14 |
| [0065](0065-a-swapped-gpus-driver-waits-for-the-old-one-to-go.md) | A swapped GPU's driver waits until the old driver is gone | accepted (2026-12-06, Saman); audit fix IM-07; amends 0046 decision 2 |
| [0066](0066-a-boot-entry-is-removed-only-when-its-disk-is-here.md) | A Simurvan boot entry is removed only when its disk is here and its partition is not | accepted (2026-12-06, Saman); audit fix IL-09; amends 0031 decision 2 |
| [0067](0067-a-damaged-hardware-record-is-made-again-at-boot.md) | A damaged hardware-plan record is kept aside and made again at boot | accepted (2026-12-07, Saman); audit fix CR-06; amends 0046 decision 1 |
| [0068](0068-every-machine-gets-its-hardwares-workaround.md) | Every machine gets its hardware's workaround: Broadcom `wl` where the chip needs it, the T2 and Surface kernels with the stock kernel kept, fwupd silent until asked, all said and undoable | accepted (2026-12-07, Saman; open questions decided 17:41); implementation pending (four pull requests, the harness first); supersedes 0047 decisions 6 and 7, amends 0042 decision 1, 0021 decision 3 |
| [0069](0069-the-summary-replaces-the-typed-disk-path.md) | The summary replaces the typed disk path: a disk chosen from a list, everything shown, two confirmations that start on the way back, only the plan shown confirmed | accepted (2026-12-08, Saman); supersedes the typed-path sentences of 0022 decision 5 and 0023 decision 1 |
| [0070](0070-only-the-simurgh-from-power-on-to-the-installer.md) | Only the Simurgh from power-on to the installer, and nothing of Arch | accepted (2026-12-08, Saman); amends 0023 decision 5, 0040 (the night), 0026 decision 3; amended 2026-12-09 (no black frame at the handover: Plymouth deactivated and the console's framebuffer on the screen before it quits) |
| [0071](0071-wl-for-linux-7-4-is-ready-before-arch.md) | `wl` for Linux 7.4 is ready before Arch's: Simurvan's broadcom-wl-dkms, built and tested, not yet given | accepted (2026-12-08, Saman) for the recipe and its workflow; giving it to machines waits for Saman (option A or B); builds on 0068, 0069, 0043 |
| [0072](0072-the-login-screen-is-the-simurgh-and-one-field.md) | The login screen is the Simurgh and one field: the boot screen carried on, nothing else on it, the passphrase drawn the same | proposed (2026-12-09); amends 0014 (what the login screen shows), 0070 decision 1 and 0034 (how the passphrase is drawn) |
| [0073](0073-a-kernel-whose-wl-does-not-build-waits-alone.md) | A kernel whose `wl` does not build waits alone, and `wl` comes with the first network | accepted (2026-12-07, Saman); amends 0068 decision 3, 0045 decision 1 |
| [0074](0074-from-the-password-to-the-desktop-one-fast-picture.md) | From the password to the desktop: one picture, a real progress line, faster than Omarchy (gate 4.5 s, toward 2 s) | proposed (2026-12-09); amends 0072 decisions 4 and 5, 0040 decision 7; builds hop `leave` of 0041; the console's night after the greeter (logind) is its next step |
| 0075 | Not used: skipped when 0076 was written (2026-12-09, #174). Kept unused rather than renumbering 0076, whose number is inside `packaging/hyprland/adopt-frame.patch` and `simurvan-adopt-frame.hpp`, whose checksums the Hyprland package pins (renumbering would rebuild Simurvan's Hyprland for a comment). The next ADR takes the next free number after the highest. | — |
| [0076](0076-the-greeter-adopts-the-boot-screens-frame.md) | The login screen starts behind the boot screen's frame; the desktop does not share the login screen's compositor | proposed (2026-12-09); builds the greeter's half of 0041's `adopt` and 0074's holder for the boot screen's exit; amends 0072 (no fade over the night when the frame is kept) and 0014 (greeter caches kept) |
| [0077](0077-the-login-screens-entrance-draws-the-simurghs-lines.md) | The login screen's entrance draws the Simurgh's lines in light, and costs the login nothing | proposed (2026-12-10); builds on 0072 (amended 2026-12-10: no lock, no eye), 0076, 0074 |
| [0078](0078-persian-only-where-the-machine-is-set-up-in-iran.md) | Persian only where the machine is set up in Iran (`Asia/Tehran`); Alt+Shift only with two layouts or more; defaults US English alone | accepted (2026-12-10, Saman); amends 0030 decision 1 |
| [0079](0079-the-covers-first-frame-is-the-login-screens-picture-of-it.md) | The desktop's cover's first frame is the login screen's picture of it: one plain texture, the same pixels | proposed (2026-12-10); amends 0074 decision 3 (how the first frame is drawn), 0076 decision 5 (one more thing the greeter leaves, for the session) |
| [0080](0080-the-theme-is-applied-again-at-each-login.md) | The theme is applied again at each login, before the desktop starts, only to the generated files whose theme output changed; an edit is kept until then, then kept as `.bak` | proposed (2026-12-10); amends 0064 decision 4 |
| [0081](0081-the-password-field-is-a-wing-that-does-not-count.md) | The login screen's password field is a wing of 13 feathers lit in a pattern that turns at each key, one line length, a glint per key, an ember shedding for a wrong password, a gilt crossfade for Tab, a hint for Caps Lock or another layout: the length is not on the screen | proposed (2026-12-10); amends 0072 decisions 2 and 4 (login screen only) |
| [0082](0082-the-login-screens-simurgh-takes-the-light-of-the-hour.md) | The login screen's Simurgh takes the light of the hour: a quiet change of the bird's light only (dawn, day, dusk, night by the machine's local clock, the same in every region), moving from the boot screen's saffron after the first frame, fixed with motion reduced; gilt and the same cover picture at every hour | proposed (2026-12-10); amends 0072 decision 1 (login screen only, while it waits); builds on 0076, 0077, 0079 |
| [0083](0083-the-boot-screens-passphrase-is-the-wing-that-does-not-count.md) | The boot screen's passphrase is the login screen's wing drawn still: 13 feathers, 7 lit in a pattern that turns at each key, one line length, in the same places to the pixel, drawn crisp for each size; a wrong passphrase leaves the feathers it lit in ember until the next key; the installed boot screen in device pixels (`DeviceScale=1`): the length is not on the screen | proposed (2026-12-10); amends 0072 decision 9 and 0070 (the installed system's device scale); builds on 0081 |
| [0084](0084-the-simurgh-gathers-flies-and-lands.md) | The Simurgh gathers, flies and lands: no *This computer* screen (a stop marked on *Welcome* or under its disk, the notes one line on *Summary*, the whole report in the log); the bird on every screen from thirty bands of feathers lit step by step, a gold thread over the card, clean typed fields; on *Done* a keyframed take-off after a finished install and a landing after a stopped one, in quadrant sub-cells and a gold ramp, every frame pure and under the tick | proposed (2026-12-10); supersedes 0025 decision 3 in part (where the report shows); amends 0023 decision 7 and 0069 (the rail) |
| [0085](0085-the-simurgh-soars-and-comes-home.md) | The Simurgh soars and comes home: after a finished install it flies a loop that stays on the screen (a crouch, three beats, a spline flown by arc length, pitched, nearer at the bottom, turning about, wings beating where it climbs, the tail fanning and wide as a brake) and lands on the same sub-cells it left, with a damped settle; a light along the thread, a glow through the bird, then *Simurvan installed in M:SS* with the time in gold and one line of what was made; 30 frames a second; the recovery key's QR code beside its words | proposed (2026-12-11); amends 0084 decisions 5 and 7 (the finished install's ending only) |
