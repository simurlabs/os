# The `simurlabs` organization

Simurvan lives in the GitHub organization **simurlabs** (2026-11-29), which
will hold more projects later:

| Repository | What |
|---|---|
| `simurlabs/os` (public) | the source, the installer ISO, CI |
| `simurlabs/pkgs` (public) | the signed pacman repository: release assets, one release per channel (ADR 0011) |

The Hark GitHub App is installed on the organization. Old URLs
(`itscallssh/callssh-os`, `itscallssh/callssh-pkgs`) redirect.

## Settings that matter

- **Settings → Actions → General:** Actions allowed; workflow permissions
  *Read repository contents*. Every workflow names the permissions it
  needs, per job where they differ (audit SH-7): only ISO's publish job (on
  a `v*` tag), Move snapshot's move and Promote's cut can write here.
- **Personal access tokens:** fine-grained tokens allowed. `PKGS_TOKEN` (a
  secret of `simurlabs/os`) is a fine-grained token with resource owner
  `simurlabs`, only `simurlabs/pkgs`, *Contents: read and write*.
- **Environments** (Settings → Environments, ADR 0144), each holding its
  signing secret, a signing-subkey-only export
  (`gpg --armor --export-secret-subkeys FPR`):
  - `testing`: deployment branches `main` only, no reviewer; secret
    `REPO_SIGNING_SUBKEY`.
  - `stable`: `main` only, required reviewer `itscallssh`; secret
    `REPO_SIGNING_SUBKEY`.
  - `release`: tags `v*` only, required reviewer `itscallssh`; secret
    `RELEASE_SIGNING_SUBKEY`.
  - `key-transition` (ADR 0145): `main` only, required reviewer
    `itscallssh`; no secret of its own; `PKG_SIGNING_KEY`, the old repository key
    `FEC6…DEFF6` whole (it has no subkeys), used by Key transition's `sign`
    job alone. It stays a repository secret (a secret cannot be read back to
    move it); the environment's reviewer is what holds the job. Delete it,
    and this environment, at the revocation stage (docs/KEY-ROTATION.md).

  `REPO_SIGNING_SUBKEY` is the export of the repository key
  `EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48`, `RELEASE_SIGNING_SUBKEY` of the
  release key `8D349A107C5C2F7E9AB34F84F48E38ABAE38252A`
  (`packaging/repo.conf`). No repository secret holds a signing key.
- Protect `main`: require the `CI` workflow before merging.
- Local clones: `git remote set-url origin https://github.com/simurlabs/os.git`.

## Building the ISO

- **By hand:** Actions → **ISO** → *Run workflow*. When it finishes (about
  20–40 min), download the `simurvan-iso` artifact: the `.iso` and its `.sha256`.
  Artifacts are kept for 14 days.
- **For a release:** tag and push (`git tag -s v0.1.0 -m v0.1.0 && git push --tags`).
  The ISO is attached to the GitHub release for that tag.

The job runs in an Arch Linux container (pinned by digest, like every
workflow's container; see RELEASING.md) with `--privileged`, which
`mkarchiso` needs. Both repositories are public, so Actions minutes are
free (standard runners).
