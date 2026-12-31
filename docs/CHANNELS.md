# Channels and updates

Simurvan has three update channels. Each is a signed package repository,
and every machine follows exactly one. Change it with
`simurvan channel set stable|rc|edge` or in the menu's Updates page; `simurvan channel` says which
one you follow and what it serves now.

| Channel | What it is | Who it is for |
|---|---|---|
| Stable | A release, and nothing else until the next one | Everyone |
| Release candidate | The next release while it is being finished: every change that passes its checks on the release's branch | People who want the next release early and will say what breaks |
| Edge | Every change that passes its checks on main | People building Simurvan |

## What each one promises

- **Nothing that failed its checks.** A change reaches Edge or Release
  candidate only after the full test run passed for it; a failing run
  publishes nothing.
- **Never backwards.** An update never installs an older version than the
  one you have, on any channel. A machine that moves to a channel behind
  it stays as it is until that channel catches up.
- **Stable is what Release candidate served.** A release is the same files,
  byte for byte, that Release candidate users ran: nothing is built again
  for Stable.
- **Every file is signed.** Packages and the repository's database are
  signed by Simurvan's key, and a mirror that serves anything else is
  refused.
- **A file never changes.** A package file, once published, keeps its
  bytes; a fix is a new version.

## How a release moves

1. A release line starts as a branch, `release/X.Y`, cut from main.
2. Every change merged to it that passes its checks reaches Release
   candidate by itself (`X.Y.0-rc.1`, `-rc.2`, ...).
3. When it is ready, its version becomes final (`X.Y.0`) and Release
   candidate serves that.
4. The release puts exactly those files on Stable.

How maintainers do each step: [RELEASING.md](RELEASING.md).
