//! The kernel's device events (uevents) for power supplies (ADR 0261).
//!
//! The kernel tells every listener on its `NETLINK_KOBJECT_UEVENT` group
//! when a charger is plugged in or out and when a battery changes state,
//! so the power-profile service sleeps until something happens instead of
//! asking the battery on a timer. Events of other devices are read and
//! passed over.

use rustix::event::{PollFd, PollFlags, Timespec, poll};
use rustix::fd::OwnedFd;
use rustix::net::{AddressFamily, RecvFlags, SocketFlags, SocketType, netlink, recv};
use std::time::{Duration, Instant};

/// The kernel's own multicast group of uevents (udev's is the second).
const KERNEL_GROUP: u32 = 1;
/// One uevent is at most a few KiB (the kernel's `UEVENT_BUFFER_SIZE`).
const MESSAGE_MAX: usize = 8192;

/// A listener for the kernel's uevents.
#[derive(Debug)]
pub struct Uevents(OwnedFd);

impl Uevents {
    /// Listen to the kernel's uevents.
    ///
    /// # Errors
    ///
    /// Fails where netlink sockets are not allowed (some containers).
    pub fn open() -> std::io::Result<Self> {
        let fd = rustix::net::socket_with(
            AddressFamily::NETLINK,
            SocketType::DGRAM,
            SocketFlags::CLOEXEC,
            Some(netlink::KOBJECT_UEVENT),
        )?;
        rustix::net::bind(&fd, &netlink::SocketAddrNetlink::new(0, KERNEL_GROUP))?;
        Ok(Self(fd))
    }

    /// Wait until a power supply changes, or at most `limit` (`None`: for
    /// as long as it takes). A socket that cannot be waited on sleeps the
    /// limit out, so a broken socket never spins.
    pub fn wait(&self, limit: Option<Duration>, fallback: Duration) {
        let deadline = limit.map(|l| Instant::now() + l);
        loop {
            let left = deadline.map(|d| d.saturating_duration_since(Instant::now()));
            match self.readable(left) {
                Ok(false) => return,
                Ok(true) if self.next_is_power_supply() => return,
                Ok(true) => {}
                Err(()) => return std::thread::sleep(left.unwrap_or(fallback)),
            }
        }
    }

    /// Whether a message waits, within `left`.
    fn readable(&self, left: Option<Duration>) -> Result<bool, ()> {
        let timeout = left.map(Timespec::try_from).transpose().map_err(drop)?;
        let mut fds = [PollFd::new(&self.0, PollFlags::IN)];
        match poll(&mut fds, timeout.as_ref()) {
            Ok(n) => Ok(n > 0),
            // A signal: the caller reads the battery once more, no harm.
            Err(rustix::io::Errno::INTR) => Ok(false),
            Err(_) => Err(()),
        }
    }

    fn next_is_power_supply(&self) -> bool {
        let mut buf = [0u8; MESSAGE_MAX];
        recv(&self.0, &mut buf, RecvFlags::DONTWAIT)
            .is_ok_and(|(n, _)| is_power_supply(buf.get(..n).unwrap_or_default()))
    }
}

/// Whether a uevent (`ACTION@DEVPATH`, then `KEY=VALUE` fields, each ended
/// by a NUL) is about a power supply.
pub fn is_power_supply(message: &[u8]) -> bool {
    message
        .split(|b| *b == 0)
        .any(|field| field == b"SUBSYSTEM=power_supply")
}

#[cfg(test)]
mod tests {
    use super::{Uevents, is_power_supply};
    use std::time::{Duration, Instant};

    /// Where netlink is allowed, a wait with nothing to hear ends at its
    /// limit (a charger event in between would only end it sooner).
    #[test]
    fn a_wait_ends_at_its_limit() {
        let Ok(events) = Uevents::open() else {
            return;
        };
        let start = Instant::now();
        events.wait(Some(Duration::from_millis(50)), Duration::from_secs(5));
        assert!(start.elapsed() < Duration::from_secs(2));
    }

    #[test]
    fn only_power_supply_events_count() {
        let ac = b"change@/devices/LNXSYSTM:00/ACPI0003:00/power_supply/AC\0ACTION=change\0DEVPATH=/devices/LNXSYSTM:00/ACPI0003:00/power_supply/AC\0SUBSYSTEM=power_supply\0POWER_SUPPLY_ONLINE=1\0SEQNUM=4521\0";
        let usb = b"add@/devices/pci0000:00/usb1/1-2\0ACTION=add\0SUBSYSTEM=usb\0SEQNUM=4522\0";
        let tricky = b"change@/x\0ACTION=change\0SUBSYSTEM=power_supply_x\0";
        assert!(is_power_supply(ac));
        assert!(!is_power_supply(usb));
        assert!(!is_power_supply(tricky));
        assert!(!is_power_supply(b""));
    }
}
