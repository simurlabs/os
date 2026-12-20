# ADR 0243: The lock screen's guard

- Status: proposed (2026-12-19)
- Date: 2026-12-19
- Builds on: ADR 0132 (the lock never waits on hypridle), ADR 0157 (the lock screen outlives its idle daemon), ADR 0036 and ADR 0038 (clients in software on vmwgfx)
- Amends: ADR 0038 decision 3, for the lock screen only
- Changes: `bin/lock` runs hyprlock under a guard (`lock --guard`); hypridle's `lock_cmd` goes through `bin/lock --idle`

## Context

Saman's VMware VM (2026-12-19; GPU VMware SVGA II 15ad:0405, vmwgfx,
Hyprland 0.57.2, Mesa 26.3.1): hyprlock dumped core (SIGSEGV) in thread
`llvmpipe-0`, in a frame of Mesa's JIT (libgallium), and the screen was
left on Hyprland's "lock screen app died" fallback, with nothing to type a
password into. `simurvan doctor` there: the desktop drawn with the GPU,
the apps in software (`/etc/simurvan/client.env`).

Why hyprlock drew with llvmpipe: on vmwgfx `client.env` gives every
client `LIBGL_ALWAYS_SOFTWARE=1` (ADR 0036, kept by ADR 0038 decision 3).
The Power panel and the menu start `bin/lock` from the shell, which runs
with that environment, and `bin/session` pushes it to systemd's user
manager, where hypridle (the idle lock, the lock before a sleep) runs. So
the lock screen inherited software drawing on a machine whose compositor
draws with the GPU, and nothing started it again when it died.

## Decision

1. **A guard.** `bin/lock` starts `lock --guard` in its own session
   instead of hyprlock. The guard holds `$XDG_RUNTIME_DIR/simurvan/lock-guard`
   (flock) while it runs, so there is one per person, and `bin/lock` starts
   no second one while it runs, even between two starts of hyprlock. It
   runs hyprlock in the foreground:
   - exit 0 (unlocked): the way it drew is kept for this Hyprland
     instance (`lock-mode`, with `HYPRLAND_INSTANCE_SIGNATURE`) and the
     next lock starts that way;
   - SIGHUP, SIGINT, SIGTERM (the end of the session): done, nothing said;
   - any other end while Hyprland still answers (the session held locked
     by Hyprland, `allow_session_lock_restore` on since ADR 0157, or not
     locked yet): said in the journal (`simurvan-lock`) and started again
     the other way, at most `SIMURVAN_LOCK_TRIES` (4) starts in all, a
     second apart; then a critical notification. Super+Ctrl+L on the lock
     screen starts a new guard;
   - Hyprland gone: done.
2. **Drawn the way the compositor draws.** The first start is on the GPU
   (`LIBGL_ALWAYS_SOFTWARE` and `GALLIUM_DRIVER` taken out of what it
   inherits) unless `/etc/simurvan/machine.txt` says every card draws in
   software (ADR 0050) or a watchdog forced this session's clients into
   software (`SIMURVAN_CLIENT_FORCED=1`, see the amendment below); then in
   software (`LIBGL_ALWAYS_SOFTWARE=1`). No machine.txt: the GPU first.

   Amended 2026-12-19: the rule first read `SIMURVAN_CLIENT_SOFTWARE=1`,
   but `bin/session` sets that on every vmwgfx session as ADR 0038's
   default for apps, so on VMware the lock still started in software
   first, the llvmpipe path this ADR avoids. A watchdog's verdict now has
   its own marker, `SIMURVAN_CLIENT_FORCED=1`, set beside
   `SIMURVAN_CLIENT_SOFTWARE=1` only by `bin/session` (the login screen's
   memory for this GPU, the shell's `shell-drew-nothing` with result
   software) and by `bin/shell-watch` when it restarts the shell in
   software. It reaches Hyprland's key bindings and the shell's Power page
   through their environment, and hypridle through systemd's user
   manager (`client-env --push` imports it there, never into the apps'
   set or D-Bus activation). A verdict found mid-session reaches a
   hypridle already running only at its next restart; the guard's
   fallback covers that start.
3. **No blur in software.** In software, when the person's
   `hyprlock.conf` sets `blur_passes` above 0, hyprlock is given a copy of
   it in `$XDG_RUNTIME_DIR/simurvan/` with `blur_passes = 0` and its
   relative `source` lines made absolute; their file is never written.
   Simurvan's own lock screen had no blur (it blurs the wallpaper since
   ADR 0250; its software copy has none). Blur in a file it sources is
   not seen.
4. **hypridle through the same path.** `lock_cmd` is
   `pgrep -u "$(id -u)" -x hyprlock >/dev/null || systemd-run --user
   --scope --collect --quiet -- /usr/share/simurvan/bin/lock --idle`: still
   in a scope of its own (ADR 0157), still naming hyprlock (the pgrep), so
   hypridle's `inhibit_sleep = 2` still holds a sleep until the session is
   locked. `--idle` never falls back to `loginctl lock-session` when
   hyprlock is missing, which would run `lock_cmd` again (the loop ADR
   0132 kept `lock_cmd` away from `bin/lock` for).
5. **`client.env` stays as it is (ADR 0038 decision 3 kept for every other
   client).** The run on Saman's VM is one run, and it does not show what
   ADR 0038 asks for: every client there drew in software, so nothing
   showed Hyprland taking a GPU client's buffers on vmwgfx; doctor's
   "drawn with the GPU" is read from the driver's name, not from Mesa's
   renderer; and the crash in llvmpipe is what `LIBGL_ALWAYS_SOFTWARE`
   gives on any machine, or what Mesa falls back to on vmwgfx with 3D
   acceleration off. The lock screen is the one exception: it now tries
   the GPU first on vmwgfx, and the guard brings it back in software if
   Hyprland refuses its buffers (a refused client is disconnected: a
   non-zero end). Its next start in that session is software.

## On the lag

The apps, the shell's bar and panels among them, stay drawn by the CPU on
vmwgfx: the likely cause of the lag Saman saw (ADR 0242). Changing that
for every client waits on a run that shows the greeter and the shell drawn
with the GPU on VMware (ADR 0038 decision 3); docs/ISO.md says how to try
it by hand.

## What is tested, and what is not

- `tests/lock_test.sh` with a stand-in hyprlock that dies of SIGSEGV on
  chosen starts: the GPU first where machine.txt names a GPU card, even
  when the lock was asked with the software set in the environment; a
  death started again in software, said in the journal, lock exits 0; the
  way that worked kept for the instance and used next, a new instance
  tries the GPU; one that always dies started exactly `TRIES` times,
  alternating, then a notification, nothing kept; four by default; no
  start again when Hyprland is gone or on SIGTERM; software first on a
  software-only machine and after a watchdog (`SIMURVAN_CLIENT_FORCED`),
  the GPU first with vmwgfx's `SIMURVAN_CLIENT_SOFTWARE` alone
  (2026-12-19; `tests/client_env_test.sh`: the marker set only for the
  watchdogs' verdicts and pushed to systemd); the copy without blur, with
  absolute sources, the person's file untouched; one guard at a time;
  hypridle's `lock_cmd` through `bin/lock --idle`, and `--idle` with no
  hyprlock never asking logind. Every earlier check of the file still
  holds (the scope, Sleep only once Hyprland holds the lock).
- Not checked: hyprlock itself on the GPU or in software on vmwgfx, or on
  any real machine; whether the patched Hyprland (ADR 0038) takes
  hyprlock's GPU buffers on VMware; the crash's own cause inside llvmpipe;
  the lag.
