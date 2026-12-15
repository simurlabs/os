# Getting and checking the ISO

Every Simurvan release on https://github.com/simurlabs/os/releases has
these files (ADR 0025, ADR 0174):

| File | What it is |
| --- | --- |
| `simurvan-YYYY.MM.DD-x86_64.iso.download.md` | where the ISO is: its archive.org link, size and SHA-256 |
| `simurvan-YYYY.MM.DD-x86_64.iso.sha256` | its SHA-256 |
| `simurvan-YYYY.MM.DD-x86_64.iso.sig` | its signature by Simurvan's release key |

The ISO itself, `simurvan-YYYY.MM.DD-x86_64.iso`, is on archive.org, as
GitHub refuses a release file of 2 GiB or more: release `vX.Y.Z` is
`https://archive.org/download/simurvan-X.Y.Z/simurvan-YYYY.MM.DD-x86_64.iso`
(the release notes and the `.download.md` give the link). Releases made
before ADR 0174 have the ISO on GitHub beside the other two. Where the ISO
comes from does not matter to the check below: the signature, from GitHub,
is what proves it is Simurvan's, not the host.

Check both before you write the ISO to a stick. The SHA-256 proves the
download is complete; only the signature, checked here against the
fingerprint below, proves it is Simurvan's. Nothing on the stick can prove
that later: the check the live system runs is on the stick itself (see
*On the stick*).

## The release key

```
8D34 9A10 7C5C 2F7E 9AB3  4F84 F48E 38AB AE38 252A
```

"Simurvan Release": it signs the ISOs and nothing else (packages are
signed by the repository key, `packaging/repo.conf`). Its public half is
`packaging/simurvan-keyring/release.asc` in this repository. The ISO is
signed with its signing subkey, which expires on 2028-12-12; the key is
renewed before then, and a new key is announced as `docs/KEY-ROTATION.md`
describes. ISOs released before ADR 0145 are signed by the earlier key
`FEC6 E025 7688 FDFC 4673  6FAA 8313 8652 895D EFF6`
(`packaging/simurvan-keyring/simurvan.asc`).

The fingerprint on this page, `release.asc` and the ISO all come from
GitHub, from the `simurlabs` organisation. Someone who took over that
organisation could change all three together, and the check below would
still pass. So compare the fingerprint with a copy you got some other way
as well: one you noted from an earlier release, or one someone you trust
read to you. A copy of it published away from GitHub is not available yet.

## With sha256sum and gpg

In the folder with the ISO, its `.sha256` and its `.sig`:

```sh
sha256sum -c simurvan-*.iso.sha256         # without sha256sum: shasum -a 256 -c simurvan-*.iso.sha256
curl -fsSLO https://raw.githubusercontent.com/simurlabs/os/main/packaging/simurvan-keyring/release.asc
gpg --show-keys --with-fingerprint release.asc   # must print the fingerprint above
gpg --import release.asc
gpg --verify simurvan-*.iso.sig simurvan-*.iso
```

Good when `sha256sum` prints `OK` and `gpg` prints `Good signature from
"Simurvan Release <release@simurlabs.github.io>"` with `Primary key
fingerprint: 8D34 9A10 7C5C 2F7E 9AB3  4F84 F48E 38AB AE38 252A`. gpg's
warning that the key "is not certified with a trusted signature" only
means you have not signed the key yourself. Anything else, such as `BAD
signature`, another fingerprint or a failed SHA-256: do not use the ISO,
download it again.

## With PowerShell

In PowerShell, in the folder with the three files:

```powershell
(Get-FileHash .\simurvan-*.iso -Algorithm SHA256).Hash.ToLower()
Get-Content .\simurvan-*.iso.sha256
```

The two hashes must be the same. For the signature, install Gpg4win
(https://gpg4win.org) and run the same `gpg` lines as above.

## On the stick

Write the ISO with any USB maker: as a whole-disk image (`dd`, Etcher,
Rufus in DD mode), as a copy of its files (Rufus in ISO mode), or keep it as
a file on a Ventoy stick. When it boots, the live system checks every file
of the stick against its signed manifest before any disk is touched, and
says which key signed it (ADR 0025, ADR 0146); *Erase and install* waits
for the check. The installer's first screen says how it stands in one line
(the file count and the key are in `/run/simurvan/install.log`):

- *The USB stick is intact and signed by Simurvan's release key*: the
  manifest is signed by the release key above, `8D34…252A`, whose
  fingerprint the installer carries.
- *The USB stick is intact, but not signed by Simurvan's release key*, in
  amber, and again on *Summary*: a development or test ISO (every ISO that
  is not a release's, ISO E2E's included), or one someone else built. You
  can still install from it; do so only if you know where it came from.
- A damaged stick is named by its file, and nothing is installed: write the
  ISO to it again. So is a manifest signed by an expired or revoked key:
  download a current ISO.

This is an integrity check: it shows the stick is as it was built and
which key signed it. It cannot show that the stick is Simurvan's, because
the key it checks against and the installer that checks are on the stick
too, and whoever rebuilt an ISO could change both. That is what the
`gpg --verify` above is for, before you write the stick.

Before any of that, the stick's boot loader checks what it loads (ADR
0147): Limine holds the BLAKE2b of its `limine.conf`, and the config holds
the BLAKE2b of the kernel, the initramfs and the menu's picture. If the
config, the kernel or the initramfs was changed or damaged after the
build, Limine stops with an error instead of starting it; write the ISO
to the stick again. (A BIOS machine, and a USB tool that starts the ISO
through its own GRUB, skip this check.) This, too, catches a change, not a forger: whoever
also changes the boot loader's 128 bytes of hash gets past it, since the
ISO does not boot with Secure Boot. Only the `gpg --verify` above tells a
release from a rebuilt ISO.

Looking for the stick never writes to the computer's own disks: they are
looked into only when no stick has answered for most of the wait (about
30 s; `simurvan.medium_wait` sets the wait), each partition read-only and
without replaying its journal (ADR 0092). An ISO kept as a file on an
internal disk is found then.

Then follow `docs/FIRST-INSTALL.md`.
