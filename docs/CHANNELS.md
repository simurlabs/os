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

## The themes

The themes the desktop ships with come from their own repository,
[simurvan-themes](https://github.com/simurlabs/simurvan-themes), as the
`simurvan-themes` package, built and signed here like everything else
(ADR 0403):

- **Edge** gets every themes commit whose checks passed there (its Check
  and Package runs), by one pull request the themes repository opens
  here, "chore(themes): Edge takes simurvan-themes <commit>"; `main`
  refuses a pin whose runs did not both pass. That pull request merges
  itself once every check of it here has passed (Themes bump auto-merge,
  `packaging/themes-bump-merge.sh`), and only if it moves nothing but the
  pin; it needs no review bot's score. Nobody has to press anything.
- **Release candidate** gets only themes tagged for the release,
  `vX.Y.Z-rc.N` (or `vX.Y.Z`), pinned by hand on `release/X.Y`.
- **Stable** gets only the themes' final tag `vX.Y.Z`: the release
  branch must pin it before its version goes final.

Rolling the themes back on Edge is reverting the bad change in
simurvan-themes: the revert is a new commit there, so once its checks pass
the bump pull request brings the old themes here under a newer version.
Reverting the bump pull request here instead pins an older version, which
publishing refuses (it never steps a channel back), so nothing would be
published until the pin moved forward again.

How maintainers do each step: [RELEASING.md](RELEASING.md).
