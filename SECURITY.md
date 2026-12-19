# Security Policy

Please do **not** open public issues for security problems.

Email itscallssh@gmail.com with a description, steps to reproduce and the
affected version. You will get an acknowledgement within 72 hours.

Supported versions: the latest release on the `stable` channel. Pre-1.0
releases receive fixes on the newest version only.

## Checking what you install

- **The ISO.** Each release carries the ISO, its `.sha256` and its `.sig`,
  signed by the release key. docs/INSTALL.md says how to check both.
  Release key: `8D349A107C5C2F7E9AB34F84F48E38ABAE38252A` (signing subkey
  `0885A0DEFBD3BC2118147A84C3400D97027FC2E2`).
- **Packages.** pacman checks every `[simurvan]` package and database
  against the keys in the `simurvan-keyring` package. Repository key:
  `EC50D592AC5F2C53B0C8F8A121B6CA97518BCA48` (signing subkey
  `59F64F624227AACE358050D5AC4CA3E6D95D0AB8`). The key that signed before
  it: `FEC6E0257688FDFC46736FAA83138652895DEFF6`.
- **The key change.** The repository is moving from the old key to the new
  one; docs/KEY-ROTATION.md gives each step, and `REPO_KEY_STAGE` in
  `packaging/repo.conf` says where it stands. While it is under way, no
  package is published or promoted: each channel keeps what it has.

Compare a fingerprint with a copy you got some other way than the page or
file it came with. All of them are kept in `packaging/repo.conf`.
