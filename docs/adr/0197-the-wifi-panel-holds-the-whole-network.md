# 0197. The Wi-Fi panel holds the whole network

- Status: proposed (2026-12-16)
- Date: 2026-12-16
- First of the panels Saman asked on 2026-12-16 to be each their own,
  modern, clean, keyboard first, and full of their own details ("what each
  panel holds", the list he approved). Ideas only from the reference
  picture he sent; nothing copied.

## Context

The Wi-Fi panel listed networks and connected to them. Anything about the
network in use (its address, its DNS, how fast or how steady it is) meant a
terminal. Changing DNS to Cloudflare or Quad9, the most asked thing, had no
place at all. Every network row looked the same, the one in use included,
and reaching the fourth one took four presses.

## Decision

1. `simurvan net` (crates/simurvan-status/src/net.rs), through `nmcli`,
   `ping`, `curl` and `qrencode`, `LC_ALL=C`:
   - `link`: the Wi-Fi network in use as JSON (device, profile, IP,
     gateway, DNS servers in use, DNS mode, band from the frequency,
     channel, link rate, bytes received and sent); null when none.
   - `dns <auto|cloudflare|google|quad9|adguard|ADDRESSES>`: sets
     `ipv4.dns` and `ipv6.dns` of the profile in use, ignoring the
     network's own servers, and applies it at once (`device reapply`);
     `auto` gives DNS back to the network. Every custom server must parse
     as an IP address.
   - `presets`: the four presets with their IPv4 and IPv6 servers. The
     panel reads them from here, so there is one list.
   - `ping ADDRESS`: five pings 0.2 s apart; sent, received, loss, average
     and jitter. All lost is a result, not an error. Only an IP address is
     accepted.
   - `speed`: 25 MB down and 10 MB up through Cloudflare's speed service.
   - `qr`: the network in use as a code a phone's camera joins. The
     password is read from NetworkManager and given to `qrencode` on
     stdin; it is never on a command line. Work and school (802.1X)
     networks say they cannot be shared.
2. The panel: the network in use stands alone at the top, framed: large
   signal bars, its name, band, channel, link rate, security and signal;
   on the right the ping to 1.1.1.1 with loss and jitter. Below it live
   speed down and up as 40 square columns each (the last 40 s), then IP,
   gateway (with its own ping), DNS and data used. Then DNS: Auto, the
   presets, or Own (a field for addresses). Then a speed test line. Then
   every other network, numbered.
3. Keys, from anywhere on the page and never while a field takes text:
   1 to 9 connect to that network, S runs the speed test, Q shows the join
   code (Q or Esc hides it), D goes to DNS where Left and Right choose.
   Walking across the presets sets only the one the arrows stop on
   (600 ms).
4. Cost: nothing runs while the panel is closed. While it is open the
   link is read every 5 s, the byte counters every second straight from
   `/sys/class/net/<device>/statistics` (no process), and the two pings
   every 10 s. The speed test and the code run only when asked. The code
   is built only while shown.
5. `qrencode` joins the installed packages.

## Consequences

- Changing DNS, checking ping and loss, measuring speed, and handing the
  network to a phone no longer need a terminal or another app.
- The speed test sends about 35 MB through Cloudflare when asked; the
  panel says so before it runs.
- Measured headless (pixman, 11 runs each, `open wifi` until the first
  pixel changes): 201 to 210 ms before, 230 to 265 ms after. The panel
  draws more than before; budgets for every surface come with step 5 of
  the architecture. Not measured on real hardware.
- Not verified on a real Wi-Fi card: the previews use a stand-in
  `simurvan` with fixed values and the sandbox's wired counters. The
  backend is tested with recorded `nmcli` and `ping` output.
- Tests: `tests/shell_wifi_test.sh` (27 checks, fails before this change)
  and nine unit tests in net.rs.
