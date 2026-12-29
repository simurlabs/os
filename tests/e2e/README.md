# End-to-end tests in a real VM

Both scripts boot a disposable Arch Linux ARM VM in QEMU (no KVM needed) on
a real btrfs disk with the Simurvan layout (`@`, `@snapshots`, `@home`,
`@log`, `@pkg`, mounted by name) and a separate FAT `/boot`.

## `run-aarch64.sh`: update, undo and rollback

Runs `guest.sh` with real pacman, snapper and btrfs, over three boots:

| | What is proven |
|---|---|
| setup | snapper config with `@snapshots` exactly as the installer does it; doctor's `rollback` check passes |
| A | `update --dry-run` as a normal user lists the upgrade and changes nothing |
| B | a good update is kept; the `/boot` copy follows the new initramfs |
| C | an update that breaks `qs` is detected and undone in place |
| D | an update that deletes the initramfs is detected, undone, kernel files put back |
| E-G | refused while another update runs, while pacman holds its lock, and without root |
| H | `rollback` to the snapshot before B; its initramfs goes back into `/boot` |
| stage 2 | after the reboot: packages, files and `/boot` are as before B, the old root is kept as `@.broken-…`, snapshots survived, updates work again; on its login screen (nobody logs in) a password typed, shown with Tab, given in with Return and refused by PAM, then typed again: the runner's three screens (`greeter-keys-*`) show it hidden again (`check_reveal.py`, audit LOGIN-TAB) |
| J | an update hangs inside pacman after deleting the initramfs; the journal says `pacman`; the power is cut (sysrq b: no sync, no unmount) |
| stage 3, K | the boot service undid it: journal finished, packages, files and `/boot` as before the cut, pacman's stale lock gone, doctor clean, `--recover` again is a no-op, updates work, snapper never sees the journal |

## `screenshot-aarch64.sh`: the real desktop

Installs Hyprland 0.57.2 and Quickshell 0.3.2 (virtio-gpu, Mesa llvmpipe),
sets the user up with `setup-user` as the installer does, logs in on tty1 so
`.bash_profile` starts Hyprland, and takes grim screenshots (`shots.sh`):
the island, a terminal, quick settings, power, the project switcher and the
Lapis theme. Use `SHOT_STEP=build|start|collect` on runners that cannot
wait for the whole run in one command.

The root filesystem is the pinned aarch64 copy (ADR 0016), built the way
the E2E workflow builds it; the guest installs the desktop from the
published `[simurvan]`, `[simurvan-core]` and `[simurvan-extra]` (ADR 0018),
so it needs network.

```sh
# apt-based arm64 host, as root (Arch's pacman and makepkg from its
# pacman-package-manager and makepkg packages):
apt install qemu-system-arm btrfs-progs dosfstools mtools linux-image-arm64 \
  libarchive-tools pacman-package-manager makepkg arch-install-scripts gnupg
export GNUPGHOME=$(mktemp -d)   # a throwaway key: pacstrap wants the copy signed
gpg --batch --quick-gen-key --passphrase '' 'throwaway <shot@simurvan.invalid>' ed25519 sign never
export KEY_FPR=$(gpg --with-colons --list-keys shot@simurvan.invalid | awk -F: '/^fpr/ { print $10; exit }')
bash packaging/aarch64-snapshot.sh all /tmp/a64
bash packaging/build-aarch64.sh /tmp/a64 /tmp/pkgs
bash packaging/make-repo.sh /tmp/a64/repo/simurvan /tmp/pkgs/*.pkg.tar.zst
SIMURVAN_REPO=/tmp/a64/repo/simurvan bash packaging/aarch64-rootfs.sh /tmp/a64 "$PWD/rootfs" \
  base snapper btrfs-progs pacman-contrib fakeroot simurvan simurvan-keyring
cargo build --release -p simurvan-cli
tests/e2e/run-aarch64.sh "$PWD/rootfs" target/release/simurvan /tmp/e2e
tests/e2e/screenshot-aarch64.sh "$PWD/rootfs" target/release/simurvan /tmp/shot
```

Never run the guest scripts on a real machine.

## `iso-x86_64.sh`: the real install (x86_64, UEFI)

Builds nothing itself: give it an ISO from `iso/build.sh`. The ISO boots in
QEMU with OVMF (its live system first says what the medium's driver cache
carries, `simurvan-installer --driver-cache`) and installs itself unattended (`simurvan-install --answers`,
started through archiso's `script=` parameter); the installed system then
boots from its own disk with systemd-boot, four times (`iso-guest.sh`):

| boot | What is proven |
|---|---|
| 1 | installed in under 15 minutes; `@`/`@snapshots`; systemd-boot; doctor has no failures; recovery service and snapper filter; Hyprland and qs start, and both are Simurvan's own builds (Quickshell for this Qt, ADR 0015; Hyprland with the vmwgfx handle release, whole by `pacman -Qkk` and the binary the desktop runs, ADR 0038); `installer/install.sh --dry-run` as the user passes every preflight check, lists every step and changes nothing; `simurvan-keyring` installed, its key trusted by pacman, `[simurvan]` first in pacman.conf with signatures required; a real update from the Arch mirrors that syncs the published signed `[simurvan]` database and keeps the simurvan under test; the NVIDIA paths it cannot fire, from the published repositories without changing the system (`nonfree-lib.sh`, R1): `[simurvan-nonfree]` synced with signatures required and offering both packages, the Maxwell, Pascal, Volta row resolved onto the system with the driver from `[simurvan-nonfree]` (or said to wait when its modules are for another linux), the Turing-and-newer row resolved from the snapshot; a good canary update kept; one that deletes the initramfs undone; rollback |
| 2 | the rolled-back system; then a power cut (sysrq b) while pacman is half way through an update that deleted the initramfs, with the fallback entry armed |
| 3 | the machine came up from the fallback entry (`simurvan-fallback-<hash>.conf`); the update was undone, the normal entry is the default again |
| 4 | the normal entry boots, with the restored initramfs |

The kernel chain (boots 8 to 13, ADR 0037) ends with a hardware row's
settings through the later path (`hw-settings-guest.sh`; ADR 0045, 0046,
and ADR 0029's E2E per fact for `modprobe` and `services`). No table row
fires in a VM, so on boot 12 the test writes one into the install's record
(the only test-only step: no product flag or hook): a row left for later
with nothing to install, a module line for `dummy` and a unit the image
has. `simurvan-hardware-later.service` then runs `simurvan update
--state-only`: a first try whose initramfs cannot be built (an mkinitcpio
drop-in of the test exits 1) is undone whole and backs off; the next try
enables the unit, writes `/etc/modprobe.d/simurvan-hardware.conf` in
Simurvan's text (read by kmod), builds both boot images again carrying it,
leaves every state fact true and a snapshot pair in snapper; then
`simurvan rollback` to its pre snapshot, and boot 13 finds the system as
it was before that update. `tests/hardware_settings_e2e_test.sh` runs the
same checks against a fake root in CI.

On boot 1 the screens are judged by their pixels on the host (QEMU's
screendump when the guest asks): `greeter` before the password
(`check_greeter.py`), `desktop` once the shell's layers are up and
`desktop-apps` with two windows open (`check_desktop.py`). The time from
the login (logind's session of saman) to the shell's island and rail in
`hyprctl layers`, asked every 0.2 s, is logged (`E2E-TIME
login-to-shell-layers`), shown in the run's speed summary and held to
its budget there (ADR 0037, amendment of 2026-12-04), with the journal of
that window and the shell's log with times in the guest's log. After the
boot is judged clean, the desktop is used as a person would, by its keys
on the German keyboard chosen at install, each result read back from
Hyprland (`hyprctl -j clients`, `activewindow`, `activeworkspace`,
`workspaces`, `layers`): Super+Enter opens foot and Super+E Nautilus, both
mapped on workspace 1; Super+T floats the focused window and tiles it
again; Super+Shift+2 moves it to workspace 2, Super+1 and Super+2 show
each workspace with its own window focused, Super+Shift+1 brings it back
and workspace 2 is gone; Super+Space opens the launcher (the shell's
menu, layer `simurvan-menu`; fuzzel's layer only without the shell) and
Escape closes it; an app (`portal_chooser.py`, which stays on the bus)
asks the portal for a file chooser, its dialog (`xdg-desktop-portal-gtk`)
maps floating and wholly on its screen, Escape closes it and the app gets the portal's answer that
nothing was chosen (Response 2 from the GTK back end, 1 from one that
cancels); Super+Q closes the focused window, then the other. A screen that
fails is in the artifact `iso-e2e-screens`; a desktop step that fails
also takes the screen as it was then (`shots/desktop-fail-N.png`) and
writes Hyprland's view of it to the guest's log. Logs are in the
artifact `iso-e2e-logs`; both artifacts are kept 90 days.

`timings.tsv` starts with the runner's CPU (`cpu`, its class, cores,
model; `tests/ci/host-cpu.sh`): the VMs run on the host's CPU, so the
seconds after it are compared with runs on the same class only (ADR
0037, amendment of 2026-12-05). The two linux packages
(`fetch-kernels.sh OUT_DIR [CACHE_DIR]`) come from the job's cache when
it has them, checked as a download is.

The installed system never reads the live simurvan repository. When the
job starts, `freeze-repo.sh POOL_DIR/repo` downloads each channel a fresh
install reads (`testing` and `testing-nonfree`): the database with its
signature and the packages it names with theirs, every signature by a key
of `REPO_TRUSTED_FPRS` (`packaging/simurvan-keyring/simurvan.asc`) and
every package the database's sha256, the whole channel again while a
publish leaves them out of step, and a failure saying so when it never
ends. The workflow leaves out the packages only a hardware row installs
(the hardware kernels, `[simurvan-nonfree]`'s driver), their database
entries kept. The runner serves that copy at
`http://10.0.2.2:8000/repo/<channel>/`, and `iso-live.sh` makes it the
installed disk's only simurvan server before its first boot
(`repo-frozen-lib.sh`), after it keeps the installer's `pacman.conf` as
`/root/e2e/pacman.conf.installed`. The files are the published, signed
ones and pacman checks them as always (`SigLevel = Required
DatabaseRequired`, the system's keyring); only the transport is the
test's. `iso-guest.sh` holds the installer's copy to `Server =
$REPO_URL/$REPO_CHANNEL`, and checks that the system's file differs from
it only in those Server lines, at the install and after the real update;
the runner fails a run whose guest never read the frozen database, or
asked for a file the copy lacks. So a publish during a run changes
nothing the run sees (run 49078782434, attempt 1: a 404 for
`simurvan.db.sig` while Packages published `testing`). Nothing that goes
into the ISO or a package names any of it, and `pacman-repo.sh` refuses
its `http://` server (`tests/repo_frozen_test.sh`).

<!-- coderabbit-ai-generated:v1 -->

<!-- coderabbit-ai-generated-section:v1:aee20a98f1b6a12f625fb168d9772fb6035acdc2e322524462a35938435a3d74 -->

Every boot of the installed system keeps its own journal
(`journal-lib.sh`), so what went wrong can be quoted from systemd's own
words. While the test runs, journald writes its files to the `@log` disk
every 5 s; before the boot ends (the next boot, the result, boot 2's power
cut) the guest records systemd's waiting jobs, its failed units, the boot
screen's and the login's units with their monotonic start and end, and
the boot's journal: `journal-<chain>-stage<n>.log` in the logs (stage n is
boot n but for the kernel chain's first boot, its boot 8, and the canary's
stage 6, boot 7). After the VMs stop, the runner reads each chain's whole
persistent journal, shutdowns and boots cut short included, with the
host's `journalctl` in a Bubblewrap sandbox (`journal-<chain>.log`). The
reader sees the guest's `@log` volume as read-only data. If the host reader
cannot read the journal format, the export records the error. Each layer is
mounted through a `qemu-nbd --snapshot`, so a layer left with a btrfs log
to replay (a time limit, a panic) still mounts. Every boot also checks
that the boot screen let go within 5 s (`plymouth-quit.service`
succeeded, by systemd's own unit times: the serial log cannot say, since
Plymouth tells systemd to stop printing status lines as it quits).

<!-- /coderabbit-ai-generated:v1 -->

Boot 1 is also watched from the boot screen to the login screen (ADR
0040): `qmp_shots.py` (`QMP_WATCH`) takes the screen every 0.1 s as raw
PPM until the guest says E2E-GREETER-READY, `check_handoff.py` sorts each
(splash, black, night, text, blank, dark, light) into `handoff.tsv` and keeps the screens
where the kind changed as `shots/boot1-handoff-*.png`. The run fails when
any screen after the first boot screen is black, when the login screen was
never seen after it, or when two screens of the handoff were more than
0.75 s apart (too far apart to tell). The dual-boot job watches its boot
1 the same way, through the passphrase asked on the boot screen.

The watch goes on through the password to the desktop (ADR 0041, ADR
0048): the guest's E2E-GREETER-READY, the password typed and its
E2E-DESKTOP-SHOWN are marks in `handoff.tsv`, and the watch ends 2 s
after the last. `check_handoff.py --held` judges both spans, from the boot
screen to the login screen and from the password to the desktop: no
`black`, `night` (the night with nothing on it), `text` (the console with
text on it) or `blank` (an empty dark screen) frame. Before the password
the guest says which hops of ADR 0041 it carries (`E2E-HANDOFF-HOPS`,
`handoff-lib.sh`); while one is missing the verdict is a `MEASURE` line
and the job stays green, once all are built a frame not held fails the
run. On boot 1 the guest writes nothing on tty1 until the desktop is up,
so no text of the test's own is on the screens judged.

The login itself is always a check (ADR 0074, `e2e_login_verdict` in
`handoff-lib.sh`). `check_handoff.py --login` judges the span from the
password to the desktop complete: no screen black or the console with
text, none darker than the login screen's background (Zafaran night), no
light screen before the cover's last dark one, a cross-fade to the
desktop that only grows lighter, the desktop last, and no two screens
more than 0.75 s apart. The desktop is complete when `hyprctl layers`
lists the island and the rail, not the cover (`simurvan-cover`), and the
cover has said it is gone (`$XDG_RUNTIME_DIR/simurvan-handoff-done`;
`e2e_desktop_complete`): before its first frame the cover is not listed
either, while the island and the rail already are. The guest reads the
cover's speed line from the journal (`SIMURVAN-HANDOFF
enter-to-desktop=MS steps=...`, from Return on the login screen to the
desktop's first complete frame) and says it as `E2E-TIME
enter-to-desktop MS`, with the steps in a `NOTE handoff speed` line; the
install job fails when it is over the gate of its runner's CPU class
(`E2E_ENTER_GATES_MS`, picked by the `cpu` row of `timings.tsv`;
`E2E_ENTER_GATE_MS`, 4500, for a class without one; lowered toward 2000
as the measured number falls) or missing. The
dual-boot job writes the same verdict to its log without failing on it.

```sh
# apt-based x86_64 host with KVM:
apt install qemu-system-x86 qemu-utils ovmf libarchive-tools python3
python3 tests/e2e/make_packages.py --no-qs /tmp/pool
tests/e2e/fetch-kernels.sh /tmp/pool
tests/e2e/freeze-repo.sh /tmp/pool/repo
tests/e2e/iso-x86_64.sh out/simurvan-*.iso /tmp/pool /tmp/iso-e2e
```

## `gpu-x86_64.sh`: how the login screen and the desktop draw (ADR 0036)

Installs unattended from the ISO once (`gpu-live.sh`); each case then boots
its own copy-on-write layer over that disk (a qcow2 backing file), so no
case reinstalls. The case reaches the guest as an SMBIOS OEM string (the
systemd credential `simurvan.e2e.case`), read before greetd by
`gpu-e2e-prep.service`. CI runs every case, two at a time (`GPU_E2E_JOBS`;
each VM has 2 CPUs and 4 GiB, a runner 4 and 16), as the job `gpu`, next to
the other jobs. Every screen named below is QEMU's own screendump, judged
on the host by its pixels: `check_greeter.py` (the login screen of
ADR 0072: the Simurgh alone on Zafaran night with the login field's
hairline under it, where the boot screen alone has none; the guest takes
that shot once its login screen is up, since the boot screen asking for a
disk's passphrase draws the same field; or `--text-login`) and `check_desktop.py` (the rail's
track and the island's surface and accents at their known places, and not
99 % one colour). `summary.md` (also the job's summary) says per case how
it drew, with which renderer, in how many seconds.

| case | What is proven |
|---|---|
| `watchdog` | boot 1: the greeter shows nothing (test-only file): text login on tty1 and the journal line naming the GPU within 30 s of greetd; the retry is remembered; doctor. Boot 2: the greeter is retried in software, draws (pixels judged), is kept for the GPU; after the login the shell shows nothing: shell-watch says so, restarts it in software with a notification naming the GPU, then says software drew nothing either; doctor |
| `vmware` | boot 1 on `-device vmware-svga`: the device is on the PCI bus, vmwgfx refuses it (below) and no DRM device is left; the machine layer claims no vmwgfx quirk; the greeter's Hyprland cannot start and the text login takes tty1 with its journal line (the screen is taken and described, not judged: it is black). With no picture, the display fallback (ADR 0052) records `no-display`, puts `nomodeset` on every boot entry and restarts the machine by itself (held by the test-only `hold-reboot` until the checks are done). Boot 2 on the same VMware SVGA with `nomodeset`: vmwgfx stays off, simpledrm drives OVMF's framebuffer, `machine.txt` says software, the greeter is on the screen (`check_greeter.py`, `greeter-vmware-fb`), doctor warns, no new fallback is asked; `simurvan machine display-retry` takes `nomodeset` out. Boot 3 on the standard VGA with the software set in a `client.env` of the person's own: kept by `machine detect`; the greeter's layer is on the screen and its screenshot passes `check_greeter.py`; the greeter's `qs`, the shell, and Nautilus (opened with Super+E, then through D-Bus activation) draw in software; neither Hyprland does; systemd's user manager has the set; doctor reports it; the desktop with Nautilus open passes `check_desktop.py` |

| `gles2` | a GPU with OpenGL ES 2.0 only (ADR 0052), on `-vga std`: the test-only file `gles2-only` gives the greeter's Hyprland Mesa's `MESA_GLES_VERSION_OVERRIDE=2.0` (never on the firmware's framebuffer). Boot 1: Hyprland's "failed to create a context with either GLES3.2 or 3.0" in the journal, the greeter's text login says what the next start does (`check_greeter.py --text-login`), the login is recorded with `cause gles-below-3`, the display fallback puts `nomodeset` on every entry and does not restart. Boot 2: simpledrm, llvmpipe; the greeter (`check_greeter.py`), the password, the desktop (`check_desktop.py`); doctor says why |
| `login-fallback` | the login's safety net (ADR 0050), on `-vga std`. Boot 1: `--prep` moves `/usr/bin/greetd` away, as a broken update could; systemd gives up on greetd (`start-limit-hit`) and its `OnFailure=` starts `simurvan-text-login.service`: agetty on tty1, whose screen says why (`the login service (greetd) stopped: start-limit-hit`), names the GPU and how to report it; the login is recorded `text`; doctor warns with where to report; the screen passes `check_greeter.py --text-login`. Boot 2: greetd is back and the greeter hangs (test-only file `greeter-hangs`); `simurvan-login-watch.service`'s deadline (30 s by a drop-in; 90 s on a person's machine) passes, its journal line says so, the text login starts 30 to 45 s after greetd and stops it, no greeter is left on the display, the screen is judged again |
| `std`, `virtio-vga`, `virtio-gpu-pci`, `qxl-vga`, `bochs-display`, `ramfb` | the GPU matrix: one boot on that QEMU display device (`-vga std`, else `-vga none -device NAME`), 200 s at most. `ramfb` is no GPU at all: OVMF's framebuffer through QEMU's ramfb, which Linux drives with simpledrm (`simple-framebuffer`), as a GPU no driver takes, or `nomodeset`, leaves it (ADR 0050). The machine layer names the driver of the card's PCI function (`bochs-drm`, `qxl`; `virtio-pci` for the virtio GPUs, whose virtio device `virtio_gpu` drives, checked apart) and claims no quirk, `client.env` needs nothing; the greeter's layer is up with no software set and its watchdog quiet; its screen passes `check_greeter.py`; the password logs in; the island and the rail are up, the shell's watchdog quiet, and the desktop's screen passes `check_desktop.py`; machine.txt's `render` line says ahead that the card draws in software and doctor says so (ADR 0050); Mesa's renderer on the card is reported (`gl_renderer.py`: GBM, EGL and OpenGL ES on the card, as Hyprland opens it) and must be llvmpipe, as machine.txt said. On the two virtio cases `simurvan machine gpu-modules` must name `virtio_gpu` and the fallback initramfs, built as the preset builds it, must hold it (ADR 0035, amendment of 2026-12-03; the `FALLBACK` lines give each card's driver, the hook that added it and the image's DRM modules). The job installs `qemu-system-modules-spice`: on the runner image QEMU's `qxl-vga` is in that module package. QEMU gives these devices no 3D, so Mesa draws with llvmpipe: this is also the machine without a GPU |

QEMU's VMware SVGA cannot show vmwgfx at work: the device has no
pitchlock, so Linux's vmwgfx refuses it ("Hardware has no pitchlock",
probe error -38; QEMU bug 1037606, closed "Won't Fix") after taking over
the firmware's framebuffer, and the screen stays black with no DRM device
at all (run 47066123228). Should a QEMU ever give vmwgfx the device, boot 1
checks the machine layer's quirk instead. That vmwgfx yields the software
set in `client.env` (and only the cursor in `env.lua`) is proven by the
Rust tests on a vmwgfx sysfs; boot 2 proves where the set goes from there.

```sh
tests/e2e/gpu-x86_64.sh out/simurvan-*.iso /tmp/gpu-e2e                 # every case
tests/e2e/gpu-x86_64.sh out/simurvan-*.iso /tmp/gpu-e2e vmware qxl-vga  # some
```


## `hardware-x86_64.sh`: what Simurvan decides on a claimed machine (ADR 0068)

One real machine's identity, from its file in `hardware/machines/`, given
to a q35/OVMF VM, then the ISO's unattended install and one boot of the
installed system. `hardware/machine.py` reads the file and turns its
claims into QEMU's arguments: DMI by `-smbios` (types 1 and 2), the CPU by
`-cpu`'s vendor, family, model, stepping and model-id with the hypervisor
flag taken away, each PCI function by a `vfio-user-pci` device (QEMU 10.1
or later) that `hardware/fakepci.py` serves on a UNIX socket (a
configuration space with the claimed ids and nothing behind it), ACPI ids
and a battery by an SSDT that `iasl` compiles (`-acpitable`). The VM's
own devices sit at fixed slots so the guest's addresses are the file's:
VGA 01.0, the network card 02.0 (the install only), the disk 03.0, the
`org.simurvan.hardware.0` virtio-serial port 04.0, claims from 05 to 1e.

`hardware-live.sh` reads the machine on the live ISO (`hardware/facts.sh`:
DMI, `/proc/cpuinfo`, PCI, ACPI ids, power supplies), keeps the install's
own preview of its hardware plan (`simurvan-installer --plan`), sends both
as a tar on the port, and installs. The installed system boots with no
network card, so a row left for the first boot with a network keeps
waiting; `hardware-guest.sh` (`hardware-e2e.service`) runs
`simurvan-hardware-later` once, and sends its facts, the install's record,
`simurvan hardware plan --json`, `simurvan hardware check`, the packages,
the enabled units, `simurvan doctor`, and the desktop's notice
(`hardware-notice`, run once after that, with `hardware/notify-send.sh` in
front of `notify-send` writing each notification down as `[URGENCY] TITLE:
BODY`). `hardware/check.py` holds both to
the file; its verdict is `WORK_DIR/result.txt`. A `claim` line is the VM
being the machine (the harness's own fault when it fails, and a VM that
never sent its facts is one); a `plan` line is what Simurvan decided. It
never asserts that a driver drives a device.

```sh
# apt-based x86_64 host with KVM and QEMU 10.1 or later:
apt install qemu-system-x86 qemu-utils ovmf libarchive-tools acpica-tools python3
python3 tests/e2e/hardware/machine.py list tests/e2e/hardware/machines
tests/e2e/hardware-x86_64.sh microsoft-surface-pro-6 out/simurvan-*.iso /tmp/hardware-e2e
```

Without a VM: `tests/hardware_harness_test.sh` (the CI's Shell job) and
`cargo test -p simurvan-doctor --test hardware_harness`, which holds every
machine file's expectations to the table, doctor and the notice (run with
stand-in `pacman` and `simurvan`; it needs `bash` and `jq`).

## The live-ISO boots: `live-lib.sh` and `host-lib.sh`

Every runner that boots the live ISO with `script=` serves `live-lib.sh`
followed by its own `*-live.sh` as one `live.sh` (`e2e_live_script`), and
starts the guest only once its HTTP server answers (`e2e_serve`; the check
is a HEAD request, so `http.log`'s GET lines are the guest's). In the
guest, `e2e_serial` sends everything to the serial log, `e2e_fetch` gets a
file with logged, bounded tries, and `e2e_finish` ends every path: tee
writes its last lines first, then the power-off, and the script stops.
A VM stopped by its own time limit is named with the variable that sets it
(`e2e_time_limit`). The ISO's own `script=` fetcher logs every try to the
serial console as `simurvan script=: ...` (`tests/live_script_test.sh`).

## One job alone, by hand

`ISO E2E` can run one test job (and for `gpu`, some of its cases) on a
branch, with the ISO of an earlier run when nothing that goes into it
changed:

```sh
gh workflow run iso-e2e.yml --ref BRANCH -f only=gpu -f gpu_cases=qxl-vga
```

`only` is `all`, `install`, `gpu`, `live`, `dualboot`, `migrate` or `hardware`; the
others are skipped. The job `ISO inputs` keys the ISO by
`tests/ci/iso-inputs.sh`: a hash of every committed file but `tests/` and
`.github/`, the main commit the tree is built on, and the compression. When
a kept ISO (3 days) has the same key, the build is skipped and that ISO is
downloaded from its run: first the fast one a pull request's run built,
then a release one. A run by hand never builds fast (ADR 0037, guarded by
`tests/iso_test.sh`): with nothing to reuse it builds the release ISO. A pull request's own run is always
whole and builds its ISO, and it is the run that decides a merge.
