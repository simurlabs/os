# ADR 0390: Memory, swap, network and stop settings ship in the package

- Status: proposed
- Date: 2026-12-31
- Why: Saman (2026-12-31) wants Simurvan faster and lighter than every
  comparable distribution. An audit of the leading Hyprland distribution
  and of CachyOS-Settings found Simurvan behind on memory and swap: it
  shipped no sysctl file, left the kernel's zswap on in front of zram,
  sized zram at half the RAM (at most 8 GiB) with a whole-device discard at
  swapon, and kept systemd's 90 s stop timeout and 10 % journal.

## Decision

All of it ships in the `simurvan` package, so an update brings it to every
machine, not only new installs. Each file is the one place its setting
lives:

1. **zram** — `/usr/lib/systemd/zram-generator.conf.d/simurvan.conf`: one
   device as large as the RAM, zstd, swap priority 100,
   `options = discard=pages` (freed pages discarded as they go; the default
   discard of the whole device at swapon holds `swap.target` for a second
   or more on large RAM). A drop-in, so it wins over the `/etc` file older
   installs have; the installer no longer writes one.
2. **zswap off** — `/usr/lib/tmpfiles.d/simurvan-zswap.conf` writes `N` at
   boot. zswap would compress pages in front of zram a second time.
3. **One sysctl file** — `/usr/lib/sysctl.d/70-simurvan.conf`:
   `vm.swappiness = 100` and `vm.page-cluster = 0` (swap is RAM: move idle
   pages early, read back one page at a time), no watermark boost and an
   earlier reclaim wake (`watermark_boost_factor = 0`,
   `watermark_scale_factor = 125`), `vfs_cache_pressure = 50`, bounded
   dirty memory in bytes (256 MiB, background 64 MiB, writeback every
   15 s) so a large copy never stalls the desktop, `kernel.nmi_watchdog = 0`,
   and BBR with `fq`, MTU probing and no slow start after idle for
   downloads over long routes.
4. **Stop** — `system.conf.d`: a hung service holds shutdown 15 s (not
   90 s); `user.conf.d`: a hung app holds logout 10 s.
5. **Journal** — `journald.conf.d`: at most 200 MB on disk (room for
   `doctor` and a bug report), 32 MB in memory.

Values follow the audited distributions where they agree; where they
differ Simurvan takes the one its own zram layout calls for (swappiness
100 with zram the size of the RAM).

## Measured

- `tests/system_tuning_test.sh` reads every file (fails before this change).
- The ISO E2E installed guest (`tests/e2e/dual-guest.sh`) checks zswap is
  off, zram is the size of the RAM at priority 100 and BBR is in use, and
  logs `systemd-analyze critical-chain swap.target` beside the boot time.

## Not in this record

The desktop's protection under memory pressure (apps in their own scopes,
systemd-oomd, the session's guaranteed memory) is its own ADR: it changes
how every app is started. Budgets for boot time and shell memory in CI are
their own change too.
