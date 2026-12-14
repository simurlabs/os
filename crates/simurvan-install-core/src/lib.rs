//! Simurvan's installer, without its interface (ADR 0022).
//!
//! * [`preflight`]: may this machine be installed to at all (live ISO,
//!   UEFI, `x86_64`, memory)?
//! * [`disks`]: the disks, and which of them may be erased: never the one
//!   the ISO runs from, never one with a mounted partition or volume, or
//!   active swap, never one under [`disks::MIN_SIZE`]. LVM volumes, RAID
//!   arrays, unlocked LUKS containers and other device-mapper devices that
//!   are active but not mounted, on this disk alone, keep it offered: the
//!   erase stops them first ([`disks::Disk::held`]); one shared with
//!   another disk refuses both.
//! * [`medium`]: the boot medium is checked against its signed manifest
//!   before any disk is touched, and the key that signed it is named:
//!   Simurvan's release key or another (ADR 0025, ADR 0146).
//! * [`answers`]: what the user chose, checked; read from the interface or
//!   from an `--answers` file.
//! * [`plan`]: everything that will happen, in words, and the only ways to a
//!   [`plan::Confirmed`] plan: the guided install's summary confirmed twice
//!   (ADR 0069), or `ERASE` repeating the disk's path in an answers file.
//! * [`rescue`]: repair an installed Simurvan from the ISO (ADR 0027 D).
//! * [`instance`]: one installer at a time; a second one is refused before
//!   it touches the running install (audit RX-IN-1).
//! * [`hardware_plan`]: what this machine's hardware needs (packages,
//!   kernel arguments, module options, services), from a table of data
//!   matched against `/sys` and `/proc` (ADR 0042).
//! * [`hardware_boot`]: the plan made again at every boot against the
//!   install's record: new hardware since the install (ADR 0046).
//! * [`hardware_install`]: what of that plan an install applies, row by
//!   row, and the record of it the new system keeps (ADR 0042 H2a).
//! * [`regions`]: time zones by country and console keymaps, as lists
//!   with search (ADR 0024).
//! * [`image`]: the system image on the ISO, checked and unpacked instead
//!   of downloading the base system (ADR 0027).
//! * [`block_image`]: step 7 writes that image onto the disk as it is
//!   (ADR 0088), or copies files when it cannot.
//! * [`root_image`]: the new system as one block image, built the same
//!   every time from the same packages (ADR 0087).
//! * [`wifi`]: join a Wi-Fi network through iwd (D-Bus), for the new system.
//! * [`events`]: the install as a checked sequence of JSON events, for
//!   the journal, the new system and a test VM (ADR 0027).
//! * [`steps`]: the install itself, step by step through
//!   [`simurvan_system::Exec`], so every step is tested against a script of
//!   expected commands. Limine goes in through [`simurvan_system::limine`],
//!   the same module `simurvan update` and doctor use (ADR 0021).

pub mod answers;
pub mod block_image;
pub mod disks;
pub mod driver_cache;
pub mod events;
pub mod firmware;
pub mod hardware;
pub mod hardware_boot;
#[cfg(test)]
mod hardware_coverage;
pub mod hardware_install;
pub mod hardware_plan;
pub mod image;
pub mod instance;
pub mod medium;
pub mod nvidia;
pub mod plan;
pub mod preflight;
pub mod regions;
pub mod rescue;
pub mod root_image;
mod secret;
pub mod steps;
pub mod wifi;

#[cfg(test)]
pub(crate) mod fake;

/// Everything that can stop an install, in words the interface shows.
#[derive(Debug, thiserror::Error)]
pub enum Error {
    #[error(transparent)]
    System(#[from] simurvan_system::Error),
    /// The machine cannot be installed to (not UEFI, not the live ISO...).
    #[error("{0}")]
    Preflight(String),
    /// An answer is not acceptable; nothing was changed.
    #[error("{0}")]
    Answer(String),
    /// The disk cannot be used; nothing was changed.
    #[error("{0}")]
    Disk(String),
    /// A step failed; the message names it.
    #[error("{step}: {message}")]
    Step { step: &'static str, message: String },
}

pub(crate) fn step_err(step: &'static str) -> impl FnOnce(simurvan_system::Error) -> Error {
    move |e| Error::Step {
        step,
        message: e.to_string(),
    }
}
