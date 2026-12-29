# Building and testing the ISO

The ISO boots a live system with `simurvan-install`, which installs Simurvan
OS to a disk you choose. Alpha: use it in a virtual machine.

## Build (on any Arch Linux machine, or in GitHub Actions)

```sh
sudo pacman -S --needed archiso btrfs-progs rust
git clone --single-branch https://github.com/simurlabs/os && cd os
sudo iso/build.sh            # about 15-30 min, needs ~6 GB free in /var/tmp
ls out/                      # simurvan-YYYY.MM.DD-x86_64.iso and .sha256
```

The ISO is compressed for size (the release profile). For a quick build you
will not publish, `sudo SIMURVAN_ISO_COMPRESSION=fast iso/build.sh` stores
the same files in zstd: larger, and about ten minutes faster (ADR 0037).
Pull request checks build that way; the ISO says which in
`simurvan/build-profile`, and only a release build is ever signed.

The ISO's Limine checks what it loads (ADR 0147): `iso/limine-iso.sh`
writes each `path:` and `module_path:` of `EFI/BOOT/limine.conf` and its
wallpaper with the file's BLAKE2b (`boot():/arch/boot/x86_64/vmlinuz-linux#…`),
and the pinned package's `limine enroll-config` puts the config's own
BLAKE2b into `BOOTX64.EFI` and `BOOTIA32.EFI`, before the medium's manifest
is made. A stick whose config, kernel or initramfs changed after the build
then stops in Limine. To change the ISO's config on purpose, enroll the
new one too, in the ESP image as in the tree:
`limine enroll-config EFI/BOOT/BOOTX64.EFI "$(b2sum EFI/BOOT/limine.conf | cut -d' ' -f1)"`
(the E2E's `esp_add_options` does this; a one-off option is typed at the
menu, whose editor stays on). This is tamper-evidence, not authenticity:
without Secure Boot, whoever changes the binary's hash as well is not
stopped. `tests/limine/hash-probe.sh` (Limine workflow) shows it on OVMF
with the pinned Limine.

Each build also writes the new system as one btrfs image (ADR 0087,
`iso/root-image.sh`: btrfs-progs 7.3 or later and a C compiler) and says
its size and SHA-256 in the log; a fast build makes it twice and stops if
the two differ. A fast build puts it on the medium
(`simurvan/image/root.btrfs`) when the ISO stays under its 2900 MiB with it,
and the install's step 7 then writes it to the disk as it is (ADR 0088); the
log says either way. A release build does not carry it yet.
`SIMURVAN_ROOT_IMAGE=0` leaves it out; `SIMURVAN_ROOT_IMAGE_CARRY=0` builds
it but leaves it off the medium.
The image is written with every block group single and its data zstd
(6 fast, 15 release); step 7 makes the installed metadata DUP again
(ADR 0090). The log gives its size, what btrfs uses, what of the file is
written (the rest are empty chunks mkfs.btrfs 7.3 keeps), its chunks by
type, and the medium with the image with and without `root.tar.zst` and
`shared.list`; a DUP chunk, uncompressed data, more empty chunks than
mkfs.btrfs leaves, or an image over three times the live root stops the
build.

When the medium carries the image, the live system boots from it too
(ADR 0089, `iso/live-root.sh`), so the root is on the medium once:
`arch/x86_64/airootfs.layer` names the image and its subvolume, and
`arch/x86_64/airootfs.sfs` is then only the live system's own layer (the
installer, the live units, what differs from the installed system, and a
whiteout for each path of the image the live system does not have). The
live initramfs mounts `root.btrfs`'s `@` read-only from the medium, the layer
over it and a tmpfs over both; the live root is the same files as before.
Copying the root to RAM is then off unless `copytoram=y` is on the kernel
command line. A release build may carry it too, when the ISO stays under
2048 MiB by the release margin (ADR 0089's bound, kept for the block image
when the ISO's own check became an 8 GiB cap); both decide on the sizes the build
measures (the log prints the image's size, how much of it btrfs uses, the
layer and the verdict), and today's image is too large for either (ADR
0089 decision 6). Without the image the live root is `airootfs.sfs` alone,
as before.

On a stick that keeps the ISO as a file (Ventoy, any multiboot stick), the
live initramfs finds the file, attaches it read-only as a loop device and
records it in `/run/simurvan/medium-device`. When archiso copies the live
root to RAM it lets that loop device go; the live system then attaches the
recorded file again, read-only, and uses it only once its ISO 9660 UUID is
the boot's `archisosearchuuid` (ADR 0175).

`build.sh` copies archiso's `releng` profile, adds the overlay in
`iso/profile`, builds the `simurvan` package (`packaging/build-packages.sh`;
what it installs and where: `packaging/stage.sh`, from `system/`) and adds
Vazirmatn and Libron (iso/fetch-fonts.sh, checksum-pinned), then runs `mkarchiso`. The installer puts
`simurvan` and `simurvan-keyring` into the new system with `pacman -U`, so
pacman owns every file, and adds the signed `[simurvan]` repository to its
`pacman.conf` (`packaging/pacman-repo.sh`): later updates come from there.

## Test in a VM (QEMU / virt-manager)

The desktop is fastest with 3D acceleration, so use virtio-gpu with
OpenGL. Every VM's settings are under *Virtual machines* below.

```sh
sudo pacman -S --needed qemu-full edk2-ovmf
qemu-img create -f qcow2 simurvan.qcow2 40G
cp /usr/share/edk2/x64/OVMF_VARS.4m.fd simurvan-vars.fd
qemu-system-x86_64 -enable-kvm -m 6G -smp 4 -cpu host \
  -drive if=pflash,format=raw,readonly=on,file=/usr/share/edk2/x64/OVMF_CODE.4m.fd \
  -drive if=pflash,format=raw,file=simurvan-vars.fd \
  -drive file=simurvan.qcow2,if=virtio \
  -cdrom out/simurvan-*.iso -boot d \
  -device virtio-vga-gl -display gtk,gl=on \
  -nic user,model=virtio-net-pci
```

In virt-manager: firmware **UEFI**, video **Virtio** with **3D acceleration**,
display **Spice** with **OpenGL**, disk 40 GB, RAM 6 GB.

1. Boot the ISO: it starts with no menu, shows SIMURVAN and opens the
   installer (ADR 0026). For the ISO's menu (to add a kernel option such
   as `nomodeset` with `e`, or the screen-reader entry), press a key
   (Space) in the first second after the firmware's logo, when Limine
   starts; on BIOS, hold Shift. Leaving the installer gives a
   shell; `simurvan-install` starts it again (try `--dry-run` first).
2. The hardware report (ADR 0025) has no screen of its own (ADR 0084):
   only a *stop* line holds the install back, marked where it applies
   (legacy BIOS or Secure Boot on under *Welcome*, a failing disk under
   it on *Disk*), with how to clear it; a note shows as one line on
   *Summary*, and the whole report is in the install log. Pick the virtual disk, set user and password, type the disk path to confirm.
3. When it says Done: power off, remove the ISO (drop `-cdrom ... -boot d`),
   boot again: Simurvan opens at its login screen; log in with the password
   you chose, and the desktop starts with the Porcelain theme. (Boot menu:
   hold Space while the machine starts.)

Unattended: `simurvan-install --answers FILE`, where FILE has `DISK=`,
`USERNAME=`, `PASSWORD=`, `HOSTNAME=`, `TIMEZONE=` and `ERASE=` repeating
`DISK` (the typed confirmation). Values are read literally, never run. The
x86_64 end-to-end test installs this way (tests/e2e/iso-x86_64.sh).

<!-- coderabbit-ai-generated:v1 -->

<!-- coderabbit-ai-generated-section:v1:e8f3b9abfe9951e7d4d55c0d44a415017e08785b0a6aecc22d6a29983565c24c -->

The live ISO can run a startup script as root through the `script=` kernel
parameter. Use a local path or an HTTPS URL with a certificate trusted by the
live ISO. HTTPS URLs only follow HTTPS redirects. For HTTP, FTP, or TFTP, also
set `script_sha256=<64 hex digits>` on the trusted kernel command line. Compute
the digest with `sha256sum` from a trusted copy of the script. The ISO checks
that the download matches before it runs. You can also supply a digest for
HTTPS.

<!-- /coderabbit-ai-generated:v1 -->

## What to check after install

| Check | Expected |
|---|---|
| `simurvan doctor` | os, uefi, root-fs, rollback, update, boot (Limine), pacman, snapper, hyprland, quickshell: pass |
| `snapper list` | snapshot "simurvan: fresh install" |
| `MOD+Return` / `MOD+Space` / `MOD+/` | terminal / launcher / key sheet |
| `Alt+Shift` | switch keyboard layouts, when there are two or more: the chosen one and Persian when installed in the `Asia/Tehran` time zone, US English and the chosen one for a keyboard that is not Latin (ADR 0030, 0078) |
| `simurvan theme check` | porcelain: ok, lapis: ok, night: ok |

Report anything else as an issue with the `simurvan doctor` output and what
the installer printed (its last screen names the step that stopped).

## Known limits (alpha)

- Whole disk or free space next to another system (ADR 0023), with optional
  LUKS2 encryption of the root (ADR 0024). Secure Boot must be off (a *stop*
  line, marked on *Welcome*); the ESP itself is never encrypted.
- Installing needs no network: the base system is unpacked from the image
  on the ISO (ADR 0027). An ISO built with `SIMURVAN_ISO_IMAGE=0` downloads
  from the snapshot's servers instead (ADR 0012, 0019).
- The desktop is Hyprland with the Porcelain theme; the Porcelain shell (rail,
  island, palette) arrives in phase 3.
- Virtual machines: see *Virtual machines* below for what each needs and
  what is not verified (VirtualBox, VMware, Hyper-V).

## Virtual machines

Simurvan runs in a virtual machine the same way it runs on a computer: the
ISO starts, the installer checks the machine, and the installed system
adapts to the GPU it finds. This section says what each kind of VM needs
and what Simurvan does there. Each point names the code or ADR it comes
from; what nobody has run is said so.

### What every VM needs

| Setting | Needed | What happens otherwise |
|---|---|---|
| Firmware | UEFI | *Welcome*'s check fails ("start the ISO in UEFI mode (legacy BIOS is not supported)") and the hardware report has a *stop* line (`preflight.rs`, `hardware.rs`). BIOS is not an install target (ADR 0021). |
| Secure Boot | off, or a firmware without it | On: a *stop* line, because Simurvan's boot loader is not signed yet. Firmware that has no Secure Boot at all is fine (`hardware.rs`). |
| CPU | x86_64 | The ISO is x86_64 only, and *Welcome* checks it (`preflight.rs`). Hosts with ARM CPUs (Apple silicon among them) cannot run it. |
| Memory | 2 GiB at least, 4 GiB or more advised | The check reads `MemTotal` and allows for the share the firmware and kernel keep: at least 1.75 GiB must be left (2 GiB less an eighth, `MIN_MEMTOTAL` in `preflight.rs`). Under that, *Welcome* and the unattended install refuse. Between that and about 3.6 GiB (`MemTotal` under 3,800,000 kB), the report notes that 4 GiB or more is recommended (`hardware.rs`). The live ISO itself starts with as little as 384 MiB, so it can say so (ADR 0035). |
| Disk | 20 GiB at least (40 GB is comfortable) | A smaller disk, or less free space next to another system, is listed but refused: "… is too small (20.0 GiB needed)" (`MIN_SIZE` in `disks.rs`). |
| Network | not needed | The base system is unpacked from the image on the ISO (ADR 0027). |
| Display | a virtual GPU; 3D acceleration where the VM offers it | See each VM below. The installer itself is a text console, so the display only matters after the install. |

The installer writes a firmware boot entry and also puts Limine at the
disk's removable path (`\EFI\BOOT\BOOTX64.EFI`). On a whole disk, a VM
whose firmware refuses or forgets the entry still starts Simurvan from
that path (a note, not a stop). Next to another system, a refused entry
is a note too: the install finishes, and the note on the finished screen
gives the steps to add the entry in the firmware's setup (ADR 0058). With
QEMU, give OVMF a writable copy of its variables, as the command above
does, so the entry is kept.

The ISO end-to-end tests run in QEMU (`q35`, KVM where the runner has it)
with 4 GiB of memory and 2 CPUs (`tests/e2e/iso-x86_64.sh`,
`tests/e2e/gpu-x86_64.sh`).

### What Simurvan does on a virtual GPU

**At install, the hardware report.** *Machine* has one `gpu` line per
display device (`hardware.rs`). None of them holds the install back:

| The report says | When |
|---|---|
| `virtual GPU (virtio), driver …` (ok) | a virtio GPU (PCI vendor `0x1af4`) with its driver bound |
| `VMware's virtual GPU, driver vmwgfx` (note) | VMware's GPU, driven by Linux's vmwgfx: the login screen and the shell draw in software here, and virtio-gpu with 3D is faster |
| `virtual GPU without 3D (…)` (note) | QEMU's standard VGA and bochs (`0x1234`), VMware's device without vmwgfx (`0x15ad`), VirtualBox's device (`0x80ee`), the `0x1b36` vendor id (QXL among them): use virtio-gpu with OpenGL (3D acceleration) |
| `…, driver …` (note: not a GPU Simurvan is tested on) | any other device with a driver |
| `…, no driver` (note) | any other device without one |

**After install, the machine layer.** At install and at every boot,
`simurvan machine detect` (`simurvan-machine.service`) writes what it
finds into `/etc/simurvan` (ADR 0028, 0036; `crates/simurvan-cli/src/machine.rs`):

- `machine.txt`, for people and for `simurvan doctor`. Tab-separated
  lines: `gpu` (card, driver, PCI vendor), `screen` (output, pixels, size
  in mm or `?`, scale), `nvidia` (each NVIDIA GPU on the PCI bus, with or
  without a DRM card: slot, `10de:` device id, the hardware table row that
  takes it, the driver that row gives, the driver bound now; ADR 0053),
  `quirk` and `compute`. A screen whose physical size is unknown (`?`,
  as QEMU's `Virtual-1` in the tests) keeps Hyprland's own scale.
- `client.env`: the environment of Hyprland's clients (the login screen,
  the shell, the apps the keys open, and through systemd and D-Bus the
  apps those start), never of Hyprland itself.
- `env.lua`: what Hyprland itself needs.
- `monitors.lua`: one rule per screen whose size is known.

A file whose first line is not the marker these files start with
("Written by `simurvan machine detect`") is the admin's and is never
replaced.

The only GPU quirk today is `quirk vmwgfx` (VMware's GPU, below). On every
other GPU, `client.env` and `env.lua` say "Nothing needed".

**On any GPU, two watchdogs** (ADR 0036; `system/usr/share/simurvan/bin/greeter`
and `shell-watch`):

- *The login screen.* If its Hyprland or Quickshell cannot start, the
  text login (`agreety`) takes tty1, and the next start tries the
  graphical one again. If it runs but its layer is not on the screen
  within 20 s, Hyprland is stopped, the text login takes tty1, and the
  next start tries once more with the clients drawing in software. When that draws, software is kept for this GPU in
  `/var/lib/simurvan/greeter/software`, and the desktop session uses it
  too (only a small regular file naming this GPU; ADR 0133). When the GPU
  changes, or after any package transaction (an update, an install), that
  is forgotten and the GPU is tried again at the next start (ADR 0159), so
  one slow or broken start never keeps software for good; when the GPU
  still draws nothing, the text login and the software retry come as
  before. The login screen's caches are emptied after every package
  transaction too.
  There is no permanent text-only mode.
- *The desktop shell.* If its rail and island are not on the screen 30 s
  after the desktop starts, it is restarted once in software, with a
  notification naming the GPU. The outcome is kept in
  `~/.local/state/simurvan/shell-drew-nothing`; when software drew, later
  sessions on this GPU start that way. Once on the screen, a shell that
  stops (a crash) is started again after 1, 2, 4, 8 and 16 s; a sixth stop
  within 10 minutes is given up with a notification, and logging out and
  back in starts it (ADR 0161).

Software drawing here means `LIBGL_ALWAYS_SOFTWARE=1`,
`QT_QUICK_BACKEND=software` and `GSK_RENDERER=cairo` for the clients only.
Hyprland keeps its own renderer: given `LIBGL_ALWAYS_SOFTWARE` it has none
left (aquamarine #360).

### QEMU and virt-manager

- **Firmware:** OVMF (edk2) without Secure Boot: `OVMF_CODE.4m.fd`, not
  `OVMF_CODE.secboot.4m.fd`. The `refuse` E2E boots the Secure Boot
  build to prove the install stops there (`tests/e2e/refuse-x86_64.sh`).
- **Display:** virtio-gpu with OpenGL is the best choice:
  `-device virtio-vga-gl -display gtk,gl=on` (above). In virt-manager:
  video **Virtio** with **3D acceleration**, display **Spice** with
  **OpenGL**.
- **Without 3D:** QEMU's `-vga std`, `virtio-vga`, `virtio-gpu-pci`,
  `qxl-vga`, `bochs-display` and `ramfb` (no GPU at all: the firmware's
  framebuffer, through simpledrm) all work, with Mesa drawing through
  llvmpipe on the CPU. This is the GPU matrix of the ISO E2E: on each one
  the login screen and the desktop are judged by their pixels, both
  watchdogs stay quiet, `machine.txt` says ahead that the card draws in
  software, Mesa's renderer is llvmpipe as it said, and doctor says
  "drawn in software by the CPU" (ADR 0050;
  `.github/workflows/iso-e2e.yml` job `gpu`, `tests/e2e/gpu-guest.sh`).
  It works but is slower; GitHub's runners have no GL, so the 3D path
  itself is not in CI.
- **Not `-vga vmware` (`-device vmware-svga`).** QEMU's device has no
  pitchlock, so Linux's vmwgfx refuses it (probe error -38; QEMU bug
  1037606, "Won't Fix"): there is no DRM device, Hyprland cannot start,
  and the login screen gives the text login. The E2E's `vmware` case
  proves exactly that. It says nothing about real VMware.
- **Optional:** the installer writes its steps as JSON lines to the
  virtio-serial port `org.simurvan.install.0` when the VM offers one
  (ADR 0027).

### GNOME Boxes

Boxes runs its machines with QEMU, so the QEMU rules above hold: UEFI
without Secure Boot, and virtio graphics, with 3D acceleration if Boxes
offers it. Boxes is not in CI and its settings are not covered here. On
*Machine*, check that `firmware` says UEFI and `gpu` says
`virtual GPU (virtio)`; if `firmware` says legacy BIOS, the install
cannot go on in that machine.

### VirtualBox

Not tested by this project: no CI runner offers VirtualBox, and no run on
it is recorded. What the code does:

- **Firmware:** turn EFI on in the machine's system settings; Secure Boot
  off.
- **Display:** whichever adapter you choose (VMSVGA, VBoxSVGA or VBoxVGA),
  the hardware report's `gpu` line and `machine.txt` say which path
  Simurvan takes. VirtualBox's own device (PCI vendor `0x80ee`) is
  reported as `virtual GPU without 3D`: Simurvan has no special handling
  for it. An adapter that Linux drives with vmwgfx is reported as
  VMware's GPU and gets everything in the VMware section below, the
  software drawing included.
- **3D acceleration:** turn it on. Without it Hyprland may not start
  (unverified). If the login screen does not draw, the watchdog gives the
  text login after 20 s and tries software rendering at the next start.

### VMware Workstation, Fusion and ESXi

- **Firmware:** UEFI, Secure Boot off. Fusion on Apple silicon is ARM and
  cannot run the x86_64 ISO.
- **Display:** VMware's own GPU, driven by vmwgfx. Hyprland cannot show
  what apps draw with the GPU there (Hyprland #16175, aquamarine #360), so
  Simurvan has every app it starts draw in software (ADR 0036):
  - `/etc/simurvan/client.env` holds the three variables above;
  - `/etc/simurvan/env.lua` turns off hardware cursors
    (`no_hardware_cursors`), so Hyprland draws the cursor;
  - `/etc/simurvan/machine.txt` says
    `quirk vmwgfx: clients draw in software (client.env), no hardware cursor`;
  - the login screen finds vmwgfx by itself too, and starts in software
    from the first boot, even before `simurvan machine detect` has run;
  - the session hands the variables to systemd and D-Bus activation, so
    Nautilus and the portals draw the same way.

  It works, but the desktop is slower than with GPU drawing: give the VM 2
  or more CPUs. An app you start from your own key needs `simurvan.client`
  in front of it (see `keys.lua`) to draw the same way; apps started
  through D-Bus get the variables anyway.
- **The lock screen** is the one exception (ADR 0243): it starts on the
  GPU when the desktop draws with it, and when it dies, its guard starts
  it again in software (`journalctl --user -t simurvan-lock` says so), at
  most four times; the way that worked is kept until you log out.
- **Simurvan's own Hyprland** (ADR 0038) carries a patch for the cause: it
  releases the TTM surface handles vmwgfx hands out
  (`DRM_VMW_UNREF_SURFACE` when `GEM_CLOSE` fails with `EINVAL` on vmwgfx),
  which Arch's Hyprland cannot. On every other driver it does exactly what
  Hyprland does.
- **To try GPU drawing:** delete the first line of
  `/etc/simurvan/client.env` (so the file is yours and is not written
  again) and the variables below it, then log in again. If the screen
  stays black, the watchdogs bring back the text login and software
  rendering. Reports of how it went are welcome.

**Not verified on VMware.** The patch has never run on VMware: QEMU
cannot run vmwgfx and no hosted CI runner offers VMware. Its CI tests run
it against stand-ins for libdrm and check that it applies to the exact
Hyprland source (`tests/hyprland_patch_test.sh`); that it fixes VMware
rests on the kernel's code, the upstream reports and one upstream
tester. The software fallback has not run on real VMware either. CI
proves its parts apart: vmwgfx leading to `client.env` (Rust tests), and
where the variables reach, on QEMU's standard VGA (the `vmware` E2E case).
The GPU matrix covers QEMU's devices only, not VMware's. Software drawing
stays VMware's default until a run on real VMware Workstation with 3D
acceleration shows the login screen and the shell drawn with the GPU. The
aarch64 build keeps Arch Linux ARM's Hyprland, without the patch.

### Hyper-V

Not tested, and Simurvan has no rule for Hyper-V's display. Use a UEFI
machine with Secure Boot turned off in its settings (with it on, the
report's *stop* line holds the install back). The report's `gpu` line
says what it found: one of the last two rows of the table above, or
`none found` when there is no PCI display device. What the desktop does
there is not known. If the login screen
cannot draw, the watchdog gives the text login after 20 s; if it does not
come up at all (greetd failing, a greeter or compositor that hangs), the
login watch gives Simurvan's text login after 90 s (ADR 0050).

### Reading what happened

```sh
cat /etc/simurvan/machine.txt           # GPU, driver, how it draws (render), screens, quirks
cat /run/simurvan/login-root/state      # the text login took tty1 at this boot, and why (root's)
cat /run/simurvan/login/state           # the greeter's record: graphical, or its own text login and why
/usr/share/simurvan/bin/client-env --print   # what the apps get
/usr/share/simurvan/bin/client-env --gpu     # the GPU line the watchdogs key on
simurvan doctor                          # check "graphics"
journalctl -b -t simurvan-greeter -t simurvan-greeter-hyprland -t simurvan-greeter-qs
journalctl -b -t simurvan-shell-watch -t simurvan-shell
journalctl -b -t simurvan-login -u greetd -u simurvan-text-login
```

`graphics` in doctor passes with "drawn with the GPU", "drawn in software
by the CPU" where Mesa has no 3D driver for the card, or "apps draw in
software" on VMware. It warns when this boot ended at a text login (with
why, and where to report it). It warns when a watchdog found a screen that drew
nothing, and says how to try the GPU again:
`sudo rm /var/lib/simurvan/greeter/software` for the login screen (the
next package transaction does that too),
`rm ~/.local/state/simurvan/shell-drew-nothing` for the shell.

## Simurvan's own installer (ADR 0022)

The ISO starts `simurvan-install` on tty1. With the system image on the
medium it goes straight to `simurvan-installer`; only an ISO built without
the image first checks the network against the snapshot's servers
(netcheck). `simurvan-installer` is a terminal interface in Rust:
*Welcome* (checks, and what in the hardware report stops the install),
*Keyboard*, *Disk* (one card per disk with a map of what is on it; the
USB stick and busy disks are never offered), *How*, *You* (user, computer
name), *Time zone*, *Summary*, *Installing*, *Done*. The Simurgh is at
the top of every screen, gathering from thirty birds as the steps go by;
on *Done* after a finished install it beats its wings three times where
it is and comes back to rest, then *Simurvan installed in M:SS* says how
long the install took (ADR 0085); after a stopped one it folds its wings
and settles (ADR 0084).

Arrows move, Enter takes, Esc goes back, on every screen; nothing asks for
a device path (ADR 0069). *Summary* shows every answer in three groups
(Storage, You, This computer; ADR 0182), the disk by model (else by how it
is attached) and size, the disk now and after, and what will be erased. Its buttons
start on *Change something*: *Install Simurvan* is reached with an arrow
and Enter, and opens "Are you sure?", whose buttons start on *Go back*;
*Erase and install* is reached with an arrow and Enter again. Only the plan
the summary showed is confirmed: if an answer or the disk changed since,
nothing starts. Technical lines (the medium check's file count and key, the
hardware table's packages, each step's commands and files) are written to
`/run/simurvan/install.log`; *Installing* shows six stages in words and
keeps the details one Enter away. The first screen says whether the USB
stick is intact and whether Simurvan's release key signed it; a stick
signed by any other key (every ISO but a release's) is said in amber there
and again on *Summary* (ADR 0146: an integrity check, not proof that the
ISO is Simurvan's).

The installer sets the console's 16 colours to the palette built on the
Simurgh logo (saffron `#D9B66C` on slate `#22262E`) while it runs and puts
them back when it leaves; elsewhere than the Linux console it keeps the
terminal's own colours and says so in the install log. It draws the logo
in the console font's half blocks.

The keyboard comes first and is loaded on the console the moment it is
chosen (`loadkeys`), so the disk's passphrase and the password are typed
exactly as they will be at the boot screen and the login screen. Only
keyboards that systemd's `kbd-model-map` gives a graphical layout are
offered: the install writes `KEYMAP=` in `/etc/vconsole.conf` (console and
boot screen) and `/etc/simurvan/keyboard.lua` (that layout, Persian second,
read by the login screen's and the desktop's Hyprland). An answers file
with a keyboard that has no graphical layout is refused before any disk is
touched. ISO E2E installs with German (the password is typed as on a
German keyboard at the login screen); the dual-boot run types the disk's
passphrase as on a German keyboard at the boot screen.

When the install has finished, the installer writes everything out and
lets go of the disk (sync, unmount, the encrypted root closed) before
*Done* asks for the USB stick to be removed; the live system runs from the
stick. It says how that went in `/run/simurvan/released` (`ok`, or the
error, and then *Done* says to leave the stick in). It partitions (whole disk or free space:
a 1 GiB ESP of its own + btrfs with `@ @home @snapshots @log @pkg`, LUKS2
if chosen), installs Arch as of the snapshot day and
Simurvan, and installs Limine (ADR 0021) with both fallback slots, then
verifies the result before offering the reboot.

The name is drawn large above every screen that has the room; there is no
small name in a corner. The steps sit as a rail at the card's left on
screens of 118 columns and 24 rows or more (each step on its own row, done
ones checked, the current one lit, "step N of 9" under them), and as one
line above the card on smaller ones (marks only where it is narrow).

The console (live and installed) uses Simurvan's own font, sized for the
screen by `simurvan-console-font.service` (`/usr/share/simurvan/bin/console-font`:
the largest of 16/20/24/28/32 px that leaves 45 rows and 120 columns,
written as `FONT=` in `/etc/vconsole.conf` unless the owner set another
font). It is Terminus Bold with the glyphs the installer draws that
Terminus lacks (check, cross, spinner, dots); `packaging/console-font/make.py`
makes it from the pinned Terminus package and `tests/console_font_test.sh`
checks the shipped files are its output and hold every character the
installer uses. *Installing*
shows a bar, each step with its state and how long it took, and under the
running step the line it is on now (the file being written, with a count).
The bar weighs each step by the time it takes on the reference machine
(`PACE_IMAGE` and `PACE_ONLINE` in `tui.rs`; the base system is most of an
install, so nine of twelve steps is not 75%), and inside a step that says
how far it is (copying the shared files: bytes) by that. Once a tenth of the
work and eight seconds are behind it, the machine's own pace so far gives
the time left, in whole minutes ("about 3 minutes left", "under a minute
left"); before that it shows none rather than a guess. A tool's tab or
escape sequence never reaches the console (the cursor would move and leave
text the interface never drew): a tab becomes a space, other control
characters go.
Enter opens the details: every command as it starts and every line it
prints (each file of the image, each package downloaded); Enter closes them.
Every line of every run also goes to `/run/simurvan/install.log` (the
details view keeps only the newest 400), each with its second, with no
control characters. A stopped install names that file, says what on the disk
changed, and offers R: the same plan again from its first step, without the
questions (step 1 releases what the stopped run left mounted or open and
removes an unfinished free-space install, ADR 0023: only partitions named
`Simurvan EFI (unfinished)` and `Simurvan (unfinished)`, the names an
install carries until its last step, ADR 0054; a finished Simurvan is
kept). ISO E2E stops a real
install at the end of the base system (genfstab taken away), checks the log,
then presses R and installs. A password's hash never shows there (`openssl`'s output is not shown, an
argument after `-p` is masked). A stopped install shows its last lines
without asking. The details are not written to the install journal.

Unattended: `simurvan-install --answers FILE` (`DISK`, `USERNAME`,
`PASSWORD`, `HOSTNAME`, `TIMEZONE`, `KEYMAP`, and `ERASE` repeating `DISK`);
`--plan FILE` shows what it would do and changes nothing. Every install
writes its steps as JSON lines (ADR 0027) to `/run/simurvan/install.jsonl`,
kept as `/var/log/simurvan/install.jsonl` in the new system, and to the
virtio-serial port `org.simurvan.install.0` when a VM offers one: the ISO
end-to-end test decides on those events (`tests/e2e/check_events.py`). The ISO
end-to-end test drives the interface to its last screen (screenshots in the
run's `iso-e2e-screens` artifact, `installer-*.png`), then installs unattended.

## A disk with an old system still active

An old LVM volume, RAID array or unlocked LUKS container on one disk, active
but not mounted, no longer makes the disk unavailable. *Where* names it in
amber ("erasing this disk stops it"), free space next to it is not offered,
and *Summary* says it is stopped and erased with the disk. Step 1 stops them
innermost first (`dmsetup remove`, `cryptsetup close`, `mdadm --stop`),
fails naming any that stays active, then wipes each old partition's
signatures before the disk's. A volume group or array that also uses another
disk is refused on both, each naming the other: stopping it would break the
other disk. Mounted volumes and active swap stay refused. ISO E2E builds LVM
inside an open LUKS container on the test disk and checks the erase stopped
both.

## Battery and BitLocker

The hardware report has a *power* line on laptops (on the charger, or on
battery with its charge). On battery under 30%, "Erase and install" does
not start the install: it asks for the charger and reads the battery again
at the next Enter (the unattended install refuses the same way). A
partition with a BitLocker signature is named on *Summary*: next to it,
how to suspend protection or keep the recovery key at hand; erasing it, that
its files are gone for good.

## Encryption by default, with a recovery key

*How* preselects encryption (ADR 0027 E); No is one key away. The
passphrase's key slot is LUKS2 with Argon2id, calibrated by cryptsetup on
this machine. A second key slot holds a recovery key: 8 groups of 6 digits
(about 159 bits, PBKDF2 since it needs no stretching), made from
`/dev/urandom`, written only to `/run/simurvan/recovery-key` on the live
system's tmpfs and passed to cryptsetup as a file, never on a command line,
in the journal, or in the install log. *Done* shows it once with how to use
it (typed at the passphrase prompt, dashes included); the unattended
install prints it only when its output is a terminal, and otherwise names
the file (ADR 0143). The dual-boot E2E opens the root with it, checks two key
slots and Argon2id, and checks no log holds it.

## Repair (R on Welcome)

R on *Welcome* repairs an installed Simurvan instead of installing one
(ADR 0027 D). It finds every partition labelled `Simurvan` (btrfs or
LUKS) with the `Simurvan EFI` partition of its disk, asks for the
passphrase or recovery key when it is encrypted (passed to cryptsetup as a
file, never on a command line), and mounts it at `/mnt` the way it boots
(`@`, its other subvolumes, the EFI partition at `/boot`). Then, each one
the installed system's own tool run through `arch-chroot`:

- back to the system as installed (`simurvan rollback --factory`);
- back to an earlier snapshot (`simurvan rollback N`), newest first;
- repair the boot loader (`simurvan boot limine-update`, then `config`;
  first, a copy of Limine on the EFI partition that is missing or cut
  short is put back from the system's limine package, and a Limine menu
  that is gone is written again the way the install wrote it, with the
  kernel command line the system keeps, last);
- check the system (`simurvan doctor`);
- a shell with the system mounted at `/mnt`.

Going back is asked once more before it is done, and keeps the current
system. Every job's output is kept in `/run/simurvan/repair.log`. Esc closes
it (unmounted, LUKS closed). ISO E2E opens the system it just installed,
runs its doctor and the boot loader repair, lists its snapshots, closes it,
and checks nothing stays mounted.

## Wi-Fi joined on the ISO goes with the system

Networks joined on the live system with iwd (`/var/lib/iwd`: WPA-PSK with a
passphrase or the 64-hex key, and open networks; hidden kept) are written
as NetworkManager keyfiles into the new system
(`/etc/NetworkManager/system-connections`, mode 0600), so it is online at
its first start. Enterprise networks are left out. The install's journal
and log name only the networks, never a key. ISO E2E adds a network to iwd
before the installs and checks the new system's keyfile and the logs.

## Wi-Fi from the installer (W on Welcome)

W on *Welcome* lists the Wi-Fi networks the live system's iwd sees (over
D-Bus with `busctl --json`, strongest first, with bars, open or
passphrase, known or connected). Enter joins one; a passphrase (8 to 63
characters) is written to iwd's own profile (`/var/lib/iwd/<name>.psk`,
0600) and never put on a command line; a refused one is removed again.
The install needs no network, but the new system gets every network
joined here (see above). Enterprise and WEP networks are not joined here.
ISO E2E makes two `mac80211_hwsim` radios, turns one into an iwd access
point, joins it through the installer and checks the new system has it.
