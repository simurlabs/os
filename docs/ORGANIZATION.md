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
  `CODEBERG_TOKEN` (a secret of `simurlabs/os`) writes the Codeberg mirror
  (ADR 0020).
- **Environments** (Settings → Environments, ADR 0144), each holding its
  signing secret, a signing-subkey-only export
  (`gpg --armor --export-secret-subkeys FPR`):
  - `testing`: deployment branches `main` only, no reviewer; secret
    `REPO_SIGNING_SUBKEY`. It also runs Promote's `cut` and `mirror`,
    which name no signing secret (ADR 0173).
  - `stable`: `main` only, required reviewer `itscallssh`; secret
    `REPO_SIGNING_SUBKEY`.
  - `release`: tags `v*` only, required reviewer `itscallssh`; secret
    `RELEASE_SIGNING_SUBKEY`; also `IA_ACCESS_KEY` and `IA_SECRET_KEY`, an
    archive.org S3 key pair (https://archive.org/account/s3.php), read by
    ISO's `archive` job alone, which puts the release ISO on archive.org
    (ADR 0174).
  - `key-transition` (ADR 0145): `main` only, required reviewer
    `itscallssh`; no secret of its own; `PKG_SIGNING_KEY`, the old repository key
    `FEC6…DEFF6` whole (it has no subkeys), used by Key transition's `sign`
    job alone. It stays a repository secret (a secret cannot be read back to
    move it); the environment's reviewer is what holds the job. Delete it,
    and this environment, at the revocation stage (docs/KEY-ROTATION.md).

  `REPO_SIGNING_SUBKEY` is the export of the repository key
  `EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48`, `RELEASE_SIGNING_SUBKEY` of the
  release key `8D349A107C5C2F7E9AB34F84F48E38ABAE38252A`
  (`packaging/repo.conf`). No repository secret holds a signing key but
  `PKG_SIGNING_KEY`.

  Pending, a settings change for Saman (audit RV-CI-3, ADR 0173):
  `PKGS_TOKEN` created again in `testing`, `stable` and `key-transition`, and
  `CODEBERG_TOKEN` in `testing` (a secret cannot be read back to be moved),
  then both deleted as repository secrets, which a workflow pushed to any
  branch can name. Until then they are repository secrets, which jobs in an
  environment read too. Every job that reads one already runs in an
  environment that is to hold it, and `tests/signing_isolation_test.sh`
  requires that. Whether `PKG_SIGNING_KEY` moves into `key-transition`
  (from the offline copy) or the transition is finished and the secret
  deleted is Saman's decision (audit RV-CI-2), recorded in an ADR when made;
  until then it stays a repository secret, as above.
- **The themes bot** (ADR 0403): the GitHub App `simurvan-themes-bot`,
  owned by `simurlabs`, installed on `simurlabs/os` only, with *Contents*
  and *Pull requests: read and write*, *Actions* and *Checks: read*. An
  App's key does not expire, so the themes reach Edge with nothing to
  renew. Its Client ID is the variable `APP_CLIENT_ID` and its private key
  the secret `APP_PRIVATE_KEY`, in both `simurlabs/os` and
  `simurlabs/simurvan-themes`: there Bump OS opens the bump pull request
  with it, here Themes bump auto-merge merges it, so the merge starts
  main's own workflows. Here the key is read only by that job, in the
  environment `themes-bump` (deployment branches `main` only, no
  reviewer); it is a repository secret for now, and goes into the
  environment when a new key is made (Settings → Developer settings of
  `simurlabs` → the App → *Generate a private key*, then set it in both
  repositories and delete the old one).
- Protect `main`: require the `CI` workflow before merging.
- Local clones: `git remote set-url origin https://github.com/simurlabs/os.git`.

## Building the ISO

- **By hand:** Actions → **ISO** → *Run workflow*. When it finishes (about
  20–40 min), download the `simurvan-iso` artifact: the `.iso` and its `.sha256`.
  Artifacts are kept for 14 days.
- **For a release:** tag and push (`git tag -s v0.1.0 -m v0.1.0 && git push --tags`).
  The ISO goes to archive.org (item `simurvan-X.Y.Z`) and its `.sha256`,
  `.sig` and `.download.md` to the GitHub release for that tag (ADR 0174).

The job runs in an Arch Linux container (pinned by digest, like every
workflow's container; see RELEASING.md) with `--privileged`, which
`mkarchiso` needs. Both repositories are public, so Actions minutes are
free (standard runners).
