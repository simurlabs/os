# 0170. The login path waits for no network, and what that costs

- Status: proposed (2026-12-14)
- Date: 2026-12-14
- Records the decision behind `system/etc/systemd/system/systemd-user-sessions.service` (added 2026-12-09), which had no ADR
- Fixes audit RX-UI-15. Edits no earlier ADR.

## Context

systemd orders `systemd-user-sessions.service` after `network.target`,
and `plymouth-quit`, `plymouth-quit-wait` and greetd are ordered after
it. On Simurvan's E2E journals of 2026-12-09, `network.target` was the
last gate of that unit on every boot: 0.27-0.34 s on later boots, 0.67-0.76
s on the first. A drop-in cannot take an entry out of `After=`
(systemd.unit(5)), so Simurvan ships the whole unit in
`/etc/systemd/system` without `network.target`, keeping `remote-fs.target`,
`nss-user-lookup.target` and `home.mount`. The unit's own comment gave the
reason, but no ADR said what the ordering had protected.

## Decision

1. **The login path keeps waiting for no network.** A login on this
   machine is local, and
   `simurvan-apps-online` waits for `network-online.target` on its own.
2. **The cost is written down.** At shutdown, units stop in the reverse
   of their start order. A login's session is ordered after
   `systemd-user-sessions`, and that unit was ordered after
   `network.target`, so every session, a remote `ssh` login among them, was
   ended before the network went down. Without `network.target` that
   order is gone: NetworkManager can stop while an `ssh` session still
   runs, and the far end then waits on a dead connection until its own
   timeout instead of seeing the session close. A session writing to a
   home over the network can lose its last writes the same way.
   At boot nothing is lost: `network.target` never meant the network is
   up, and `nss-user-lookup.target`, which a network account directory
   orders itself before, stays.
3. **One copy, kept in step.** The unit is systemd's own text minus
   `network.target`; `tests/greeter_test.sh` holds the parts the login
   path relies on (the gates kept, systemd's own program). When systemd
   changes the unit, the copy is updated by hand from
   `units/systemd-user-sessions.service.in`.

## Accepted residual risk

- At reboot or power-off, an `ssh` session can be cut off by the network
  going down instead of being closed, and a network home can lose a
  session's last writes, as decision 2 says. Simurvan sets up neither
  `sshd` nor a network home; a machine set up for them by hand meets this.
- Bringing back only the shutdown order (`network.target` in `After=` and
  greetd and plymouth-quit no longer after this unit) was not taken: it
  moves the login screen's own gates, and would have to be timed again in
  the E2E.
- A change to systemd's unit is not caught by a test: the copy can drift
  until someone compares it.

## Consequences

- The boot screen and the login screen no longer wait for
  NetworkManager's start.
- Anyone adding network accounts or a network `/home` to Simurvan starts
  from this ADR.
