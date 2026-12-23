# ADR 0294: The Wi-Fi panel opens on what is true, and measures for real

- Status: proposed (2026-12-23)
- Date: 2026-12-23
- Builds on: ADR 0197 (the network in use), ADR 0211 (rows, quality), ADR 0271 (traffic from /sys), ADR 0289 (only what is needed)
- Changes files: `shell/services/Status.qml`, `shell/services/Net.qml`, `shell/services/WifiRows.js`, `shell/services/Traffic.js`, `shell/panels/pages/WifiPage.qml`, `crates/simurvan-status/src/net.rs`; tests

## Context

Saman (2026-12-23, 23:22): connected, he opens the Wi-Fi panel and at
times it is empty, as if there were no Wi-Fi, and fills a moment later;
he wants it with no delay and no bug, and the ping and the internet speed
real.

Why it happened:

1. The network in use was read from the list `simurvan wifi list
   --rescan` gives, run only when the panel opens. A rescan takes seconds;
   until it answered the list was empty, so the panel said "Not connected",
   "Pick a network" and "No network in range" while connected. A scan
   asked for while one ran was dropped, and a failed read emptied the list.
2. The tools (Speed, Share, DNS, Details) and the hairline above them were
   shown only once `simurvan net link` had answered, read only while the
   panel is open: they appeared a moment after it opened, and the panel
   jumped.
3. The pill said "Checking" until the first ping, which also waited for the
   link; numbers measured on one network stayed when another was joined.
4. The speed test downloaded 25 MB within 15 s: on a line under about
   13 Mbit/s it ran out of time and said "Failed"; and its rate counted the
   name lookup, the TLS handshake and the wait for the first byte, so it
   read a fast line as slower than it is.

## Decision

1. **The network in use is NetworkManager's live word**
   (`Status.liveWifi`, already used by the bar), never late:
   `WifiRows.withLive` marks the row in use from it, with its live signal,
   and adds it as a saved row when the list has not got it yet. Wi-Fi off,
   no row is in use; when the live word names no network
   (connected to none, or not read yet) the list stands, so a live word
   not ready never says "Not connected".
2. **The list is read before the panel opens**: once at start and whenever
   the network in use changes, from NetworkManager's last scan (no new
   scan, quick). Opening the panel asks for a fresh scan behind what is
   shown. A scan asked for while one runs runs after it; a failed read
   keeps the last list.
3. **The tools stand from the first frame** whenever a network is in use.
4. **Link and delay are read as soon as the network changes** (1.5 s after
   NetworkManager says connected, when the address is set) and at start,
   open panel or not: one read of each, nothing repeating. What was
   measured on the last network (link, delays, speed) is dropped at once
   when another network is in use (a moment with no word and back to the
   same network keeps it);
   a ping that ends after the network changed is not shown. While the
   panel is open the delay is measured every 5 s (was 10 s) and at once on
   opening. A failed link read keeps the last link.
5. **A real speed test.** Each way in two steps: an estimate of how fast
   the line is (Review), then one transfer sized for about six seconds
   down and five up,
   so a slow line is measured whole and never cut off, and a fast one long
   enough to leave its slow start. Its rate counts only the time bytes
   move (`curl`'s start-of-transfer to its end), not the lookup, the
   handshake or the wait for the first byte (`net::transfer_rate`,
   `net::sized_for`). Through Cloudflare's speed service, as before.
6. The DNS presets are read once at start, not on the first opening (the
   first panel named a preset DNS "Automatic" until they came); until the
   link and presets are read, the DNS tile says "…" rather than guess.
7. **While it measures, the tile shows the line's real rate right now**
   (from the same /sys byte counters as the panel's rates), down while it
   downloads, up while it uploads; after, the answer in true digits:
   "↓93 ↑42", one decimal under 10 ("↓4.2 ↑0.8").

## Review (#348)

- **No reading from another network.** Each link read, ping and speed
  test remembers the network it started on; a result that ends after the
  network changed is dropped (a late link read no longer brings back the
  old address, DNS, or a ping of the old gateway).
- **Nothing is swallowed.** A ping or link read asked for while one runs
  (for instance the last network's) runs again as soon as it ends, so the
  new network is measured even with the panel closed. The router is
  pinged only once this network's gateway is read, never at a stand-in
  address.
- **A slow line is measured, not failed.** The estimate starts small
  (100 kB down, 50 kB up: 8 s at 0.1 Mbit/s, inside the 15 s limit) and
  grows tenfold while a transfer moves in under half a second (to 10 MB
  and 5 MB); the measured transfer is then sized from it (100 kB to
  100 MB down, 50 kB to 25 MB up).
- **No lock where security is not known**: the live row added before the
  list claims no security; the lock shows only where the list says the
  network is secured.

## Consequences

- With Wi-Fi connected, one `simurvan net link` and one ping at start and
  on each change of network while the panel is closed; nothing repeats.
- The speed test moves about as much data as the line carries in eleven
  seconds plus its estimate, at most 141.65 MB; no speed claim is made.
- Tests: `tests/shell_wifi_test.sh`, `tests/shell_logic_test.sh`
  (`withLive`, `mbit`, `speedWords`, `liveSpeed`), `cargo test -p
  simurvan-status` (`transfer_rate`, `sized_for`, the four transfers).
