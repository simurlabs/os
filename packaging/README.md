# Packaging

`simurvan` is installed as a pacman package, so pacman owns every file and
`pacman -Qkk simurvan` can tell whether one changed.

| Path | What |
|---|---|
| `system/` | the installed tree, as it lands on disk (services, hook, snapper filter, Hyprland files, skel) |
| `packaging/stage.sh DESTDIR BIN` | the one definition of the layout: `system/` plus the binary, the shell, rendered themes, docs, and the sealed `MANIFEST.sha256` |
| `packaging/simurvan/PKGBUILD` | the package, built from this checkout |
| `packaging/build-packages.sh OUT [--bin BIN] [--quickshell] [--hyprland] [--plymouth] [--greetd] [--simurvan-nvim] [--yaru-icon-theme] [--yay] [--heroic-games-launcher] [--nvidia-580xx] [--only PACKAGE]...` | runs makepkg on Arch as a system account made for that build alone and removed after (never one the machine had); used by CI, the ISO and `install.sh`; `--only linux-t2` / `--only linux-surface` builds one hardware kernel alone, its signers' keys in a keyring of the build account's own |
| `packaging/quickshell/PKGBUILD` | Quickshell built against the snapshot's Qt (ADR 0015) |
| `packaging/hyprland/PKGBUILD` | Hyprland with Simurvan's vmwgfx handle release (ADR 0038): the patch, its header, x86_64; `tests/hyprland_patch_test.sh` checks them |
| `packaging/plymouth/PKGBUILD` | Plymouth as Arch builds it, closing its last framebuffer (CLOSEFB) on `quit --retain-splash` (ADR 0049), x86_64; `tests/handoff_patches_test.sh` checks the patch |
| `packaging/greetd/PKGBUILD` | greetd as Arch builds it, with `keep_graphics_mode` in `[terminal]` (ADR 0049), x86_64; `tests/handoff_patches_test.sh` checks the patch and runs greetd's tests |
| `packaging/yaru-icon-theme/PKGBUILD` | the Yaru icon theme (ADR 0236): its release tarball pinned by tag and SHA-256, the icons alone (Yaru, Yaru-dark) with `Inherits=Adwaita,hicolor`, and the GTK settings and GSettings default that name it, so they name it only where it is; x86_64; `build-packages.sh --yaru-icon-theme`; `tests/icon_theme_test.sh` builds it from its recipe and checks it |
| `packaging/yay/PKGBUILD` | yay, the terminal's AUR helper (ADR 0362): its release tarball pinned by tag and SHA-256, Go modules checked against go.sum, every Go cache under `$srcdir`, `check()` runs it; x86_64; `build-packages.sh --yay`; installed from the medium at step 9; never called by the menu or `simurvan update`; `tests/yay_package_test.sh` (`YAY_BUILD=1` builds it) |
| `packaging/heroic-games-launcher/PKGBUILD` | Heroic, the Install page's Games launcher for Epic, GOG and Amazon (ADR 0365): its upstream release (GPL-3.0-only) repackaged, pinned by tag and the SHA-256 upstream publishes, its desktop entry pinned too; `/opt/heroic` with `/usr/bin/heroic`, chrome-sandbox never setuid; x86_64; `build-packages.sh --heroic-games-launcher`; installed only from the menu; `tests/heroic_package_test.sh` (`HEROIC_BUILD=1` builds it) |
| `packaging/nvidia-580xx-utils/PKGBUILD`, `packaging/nvidia-580xx/PKGBUILD` | NVIDIA's 580 legacy driver for Maxwell, Pascal and Volta (ADR 0042 H2b): its user space, and its kernel modules built for the snapshot's exact `linux` (`_linux`, followed by `move-snapshot.sh`); x86_64; `tests/nvidia_580xx_test.sh` checks them. Not free software: published to `[simurvan-nonfree]` only (ADR 0043), never to `[simurvan]` |
| `packaging/broadcom-wl-dkms/PKGBUILD` | Arch's `broadcom-wl-dkms` 6.30.223.271-50 (Broadcom's `wl` as DKMS source) with one patch more, `024-linux704.patch`, for Linux 7.4 (ADR 0071); `pkgrel` 50.1; x86_64; `build-packages.sh --only broadcom-wl-dkms`. `tests/broadcom_wl_test.sh` checks the recipe, and the Broadcom wl workflow (`tests/broadcom_wl_build.sh`) builds `wl` with DKMS from it and from Arch's on the snapshot's `linux` and `linux-lts` and on 7.4. Not free software, and published nowhere yet: the `broadcom-wl` row still installs Arch's package |
| `packaging/linux-t2/PKGBUILD`, `packaging/linux-surface/PKGBUILD` | Simurvan's hardware kernels (ADR 0068 decision 4): Arch's `linux` of one release (`_arch_linux`) with t2linux's patch set (Apple T2 Macs) or linux-surface's (Microsoft Surface), each pinned to one full commit, every source checked by its SHA-256 (the kernel tarball and Arch's patch by their PGP signatures, against `packaging/hardware-kernels/keys`); a kernel and its `-headers`, under a release of their own (`-t2`, `-surface`) so the stock `linux` stays installed beside them; built by `packaging/hardware-kernels/kernel.sh`, x86_64, free software in `[simurvan]`; `tests/hardware_kernels_test.sh` checks them short of makepkg |
| `packaging/bump-hardware-kernel.sh RECIPE COMMIT [--arch-linux VERSION-REL]` | the only way a hardware kernel's pin moves, in a reviewed pull request (never with the weekly snapshot): reads the commit itself, refuses one for another kernel and a tarball kernel.org does not list, writes only the recipe's pin block |
| `packaging/hardware-kernels/plan.sh [--would-build [--changed FILE]] CHANNEL [DB]` / `verify.sh RECIPE PACKAGE...` | which hardware kernels a channel lacks at their recipes' versions (the Packages workflow's `hardware-kernels-plan` job builds only those, one runner each, outside the publish lock; `--would-build` is the build-only Hardware kernels workflow's, on a pull request touching them or by hand: each kernel the change touches, published or not, built and checked, nothing published), and the check of what a build made before it is published (one release with the recipe's suffix, `pkgbase`, the x86 boot signature, the keyboard's modules before unlock as module files or built in, headers that build a module whose vermagic is the kernel's) |
| `packaging/nonfree.sh plan CHANNEL` / `verify PACKAGE...` | `[simurvan-nonfree]` (ADR 0043): whether the Packages workflow's `nonfree` job builds (refused when the recipe's `linux` is not the snapshot's), and the check that what it built is the whole set for the snapshot's `linux` before it is published; `tests/nonfree_test.sh` |
| `packaging/repo-audit.sh channel CHANNEL` / `table CHANNEL` | Release step R1: what a published channel serves, read back and held to the commit (every database and package signed once by a key of `REPO_TRUSTED_FPRS`, not expired or revoked (`packaging/signature.sh`, the rule `packaging/release-iso.sh`, `packaging/key-transition.sh` and the installer's medium check hold a signature to too), and the file its database names; `[simurvan]` free and at its recipes' versions, the hardware kernels and their headers included; `[simurvan-nonfree]` the whole set for the snapshot's `linux`, its modules under that kernel, its user space with what the 580 row relies on), and every x86_64 row of the hardware table installable from the snapshot and `testing-nonfree`; the Packages workflow's `audit` job; `tests/repo_audit_test.sh` |
| `packaging/simurvan-keyring/PKGBUILD`, `simurvan.asc`, `release.asc` | the keyring pacman trusts: exactly `REPO_TRUSTED_FPRS` (`simurvan-trusted`) and `REPO_REVOKED_FPRS` (`simurvan-revoked`) of `repo.conf`, whose public halves `simurvan.asc` holds and nothing else; `release.asc` is the release key, which signs ISOs and is never shipped (ADR 0145, docs/KEY-ROTATION.md) |
| `packaging/check-packages.sh CHANNEL PACKAGE...` | what a publish may sign (audit RV-CI-1): each file is the package its own `.PKGINFO` names (`PKGNAME-PKGVER-ARCH.pkg.tar.*`, the name `repo-add` lists), a name this checkout's recipes build (`NONFREE_PACKAGES` on a `-nonfree` channel), and a `simurvan-keyring` this publish signs is this checkout's (`check-keyring-package.sh`), whatever the file is called; `publish-github.sh` runs it on every package, and the Packages, hardware kernel and aarch64 publish jobs before their key is imported |
| `packaging/keyring-accepts.sh KEYRING SIG FILE...` / `--holds KEYRING FPR [SIGNING_FPR]` | would a machine whose `[simurvan]` keys are this `simurvan-keyring` take these signatures (`packaging/signature.sh`'s rule, the signer's primary in `simurvan-trusted` and not `simurvan-revoked`, the signing key held: no `NO_PUBKEY`), or a signature by this key (ADR 0145, docs/KEY-ROTATION.md); `publish-github.sh` holds every publish to the keyring its channel serves and the one the new database names, `KEEP_SIGS=1` and `EXACT=1` included, and Promote's reconcile holds stable's lock to it before it imports the key |
| `packaging/check-keyring-package.sh PACKAGE` / `packaging/key-transition.sh PACKAGE` | the one-time move to the new repository key (ADR 0145): a built keyring held to this checkout (files, lists, keys packet for packet), then signed by the old key and published into `REPO_TRANSITION_CHANNELS` with each database signed by the old key alone, each signature held to `packaging/signature.sh`; only while `REPO_KEY_STAGE=transition`, only in Key transition's `sign` job |
| `packaging/build-aarch64.sh WORK OUT [--quickshell]` | builds the same packages for aarch64 inside an Arch root made only from the pinned copy (ADR 0018); used by the aarch64 Packages workflow |
| `packaging/hardware-coverage.sh [OUT]` | the hardware coverage data (ADR 0044): the snapshot's `linux` and firmware read from the archive into `hardware-coverage/linux.tsv` (PCI ids and firmware packages of the drivers in `hardware-coverage/scope.conf`, NVIDIA's README ids); `hardware-coverage/coverage.toml` decides each driver; the Move snapshot workflow runs it; `tests/hardware_coverage_test.sh` and the `hardware_coverage` unit tests check it |
| `tests/package_test.sh` | builds, installs, checks and removes the package (CI, Arch container) |

<!-- coderabbit-ai-generated:v1 -->

<!-- coderabbit-ai-generated-section:v1:0f250ef40198ea4408c49751e41aa365570f4515c8846c144d35eec89f99a0d5 -->

For a local aarch64 build, create a fresh workspace as root (for example,
`mktemp -d /tmp/a64.XXXXXXXX`) and use it for both `aarch64-snapshot.sh all`
and `build-aarch64.sh`. The privileged scripts require root ownership and
reject directories writable by other users. A root-owned sticky parent such
as `/tmp` is allowed. For `aarch64-rootfs.sh`, give a new destination under a
protected parent and keep optional `SIMURVAN_REPO` files under root control.

<!-- /coderabbit-ai-generated:v1 -->

Installed paths (ADR 0028): everything Simurvan owns is under
`/usr/share/simurvan/`, by purpose: `bin/` (greeter, session, text-session, firstboot,
setup-user, console-font, pacman-fetch, pacman-repo, apps-online, open-app; mode 755), `config/`
(greetd.toml, repo.conf), `hypr/` (the desktop's sections and their loader
`layers.lua`), `greeter/`, `shell/`, `themes/`, `boot/`, `fonts/`, `skel/`,
all sealed by `MANIFEST.sha256`. Outside it, only what another tool reads in
its own place: `/usr/bin/simurvan`, `/usr/lib/systemd/{system,user}/`
units and drop-ins, `/usr/share/libalpm/hooks/*simurvan*.hook`, real copies
of the boot screen in `/usr/share/plymouth/themes/simurvan/` and of the
console fonts in `/usr/share/kbd/consolefonts/` (mkinitcpio copies them into
the initramfs, where a link could dangle; doctor compares each copy with
its source), `/etc/fonts/local.conf` and `/etc/snapper/filters/simurvan.txt`
(backup files), the license and docs. `/usr/lib/simurvan/` holds only
links into `bin/` and `config/` for one transition, so an existing install
keeps working while it updates; `stage.sh` refuses a dangling one. Nothing
under `/usr/local`.

The package enables `simurvan-update-recover.service` itself: a system that
cannot finish an interrupted update is not safe to update.

Installed systems get this package from the signed repository
`simurlabs/pkgs` (`packaging/repo.conf`): the ISO installer and
`install.sh` install `simurvan-keyring` and add the `[simurvan]` section in
front of the Arch repositories with `packaging/pacman-repo.sh`, so the next
`simurvan update` takes `simurvan` from it. Next (ADR 0004): the pinned desktop
packages in the same repository.

## [simurvan-nonfree] (ADR 0043)

Software that is not free (`NONFREE_PACKAGES` in `repo.conf`: NVIDIA's 580
legacy driver) has its own signed repository, `[simurvan-nonfree]`, signed
with the same key, published **only** on GitHub releases of
`simurlabs/pkgs`, tagged `<channel>-nonfree` (`testing-nonfree`; there is no
`stable-nonfree` yet). It is never copied to the Codeberg mirror, whose terms
take free software only: `mirror-sync.sh` refuses `-nonfree` channels and
any channel naming a nonfree package, and `publish-github.sh` keeps nonfree
packages out of every free channel.

- The Packages workflow's `nonfree` job builds it (`build-packages.sh --only
  nvidia-580xx`) after CI on main, by hand and daily, only when its versions
  are not published, only for the snapshot's `linux`, and publishes the whole
  set or nothing (`nonfree.sh plan`, `nonfree.sh verify`). It does not depend
  on the `publish` job, nor that job on it.
- The installer reads it when the hardware plan has a row with `nonfree`
  packages and the install downloads its packages (not from the system
  image), and installs them in the same `pacstrap` transaction once pacman
  resolves them with the base set (the modules depend on exactly the `linux`
  installed). Otherwise the row stays pending, with the reason.
- `pacman-repo.sh` writes `[simurvan-nonfree]` into a system's `pacman.conf`
  when, and only when, one of its packages is installed there;
  `pacman-repo.sh --print-nonfree` prints the section alone.
- A new `linux` without modules built for it yet: pacman refuses the whole
  upgrade (the modules depend on `linux=VERSION`), `pacman-fetch.sh` says so,
  and nothing changes until the nonfree job has published modules for it.
