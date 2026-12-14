//! Step 7 writes the new system as one block image (ADR 0088, S1b of ADR
//! 0086; the image is ADR 0087's).
//!
//! The ISO carries the root file system the install would otherwise make
//! file by file: [`BLOCK`] beside the archives in [`crate::image::DIR`], a
//! btrfs with the install's subvolumes, its data compressed when it was
//! built. Step 7 copies it onto the root partition, or the opened LUKS
//! volume, as it is: one sequential stream in [`CHUNK`]-sized writes, a
//! reader thread filling the next buffer while the last one is written,
//! and one sync at the end. Nothing is decompressed or compressed again.
//!
//! What this module decides, so the install's steps only run it:
//!
//! * [`Super`]: the image's btrfs superblock, read without the kernel:
//!   magic, file system UUID, size, sector size, label;
//! * [`plan`]: whether the image may be written to a device of a given
//!   size, refusing (with the reason, for the fallback's note) an image
//!   that is not whole, not the install's (another label, another sector
//!   size), not covered by the medium's signed manifest, or larger than
//!   the partition;
//! * [`chunks`]: the writes, in order, each a whole number of sectors;
//! * [`verify`]: the image's SHA-256 against the manifest's, before a
//!   byte reaches the disk;
//! * [`write`]: the copy itself, then one `fsync` of the device;
//! * [`after_write`]: what makes the copy this machine's own and fits it
//!   to the partition: `btrfstune -M` with a new UUID (the superblock only,
//!   ADR 0088 decision 2), then, once the subvolumes are mounted as step 5
//!   mounts them, `btrfs filesystem resize max`.
//!
//! Every refusal or failure before the copy is mounted as the new system
//! leaves the device to the file-copy path (ADR 0027, ADR 0039), which
//! makes its own file system over it: a missing or damaged image never
//! stops an install that the archives can still do.

use sha2::{Digest, Sha256};
use std::io::{Read, Seek, SeekFrom, Write};
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::{Path, PathBuf};

/// The block image's name in [`crate::image::DIR`] on the medium.
pub const BLOCK: &str = "root.btrfs";

/// The fast ISO's size limit (ADR 0037: its medium test's 3 GiB stick),
/// which decides whether a fast build carries the block image (ADR 0088
/// decision 5, `iso/root-image.sh` `root_image_carry`).
pub const FAST_LIMIT_MIB: u64 = 2900;

/// One write: large and sequential, so the disk sees few, long requests.
pub const CHUNK: usize = 16 << 20;

/// The sector size `mkfs.btrfs` gives the image: 4 KiB on every
/// architecture since btrfs-progs 6.7 (before it, the build machine's page
/// size). The image's superblock must say so; every write is a whole number
/// of them.
pub const SECTOR: u64 = 4096;

/// Where btrfs's primary superblock is, and its size.
const SUPER_AT: u64 = 0x1_0000;
const SUPER_LEN: usize = 4096;
const MAGIC: &[u8; 8] = b"_BHRfS_M";

/// What step 7 reads of a btrfs superblock.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Super {
    /// The file system UUID (what `blkid` and fstab name).
    pub fsid: [u8; 16],
    /// The file system's size in bytes.
    pub total_bytes: u64,
    pub sectorsize: u32,
    pub label: String,
    /// The UUID its metadata carries, when it differs from [`Self::fsid`]
    /// (`btrfstune -m`/`-M` set it; the image's own is the zero UUID).
    pub metadata_uuid: Option<[u8; 16]>,
}

fn le_u64(b: &[u8], at: usize) -> u64 {
    let mut x = [0u8; 8];
    x.copy_from_slice(&b[at..at + 8]);
    u64::from_le_bytes(x)
}

fn le_u32(b: &[u8], at: usize) -> u32 {
    let mut x = [0u8; 4];
    x.copy_from_slice(&b[at..at + 4]);
    u32::from_le_bytes(x)
}

/// The incompat bit `btrfstune -m`/`-M` sets (`METADATA_UUID`).
const INCOMPAT_METADATA_UUID: u64 = 1 << 10;

impl Super {
    /// The superblock in `b` (its [`SUPER_LEN`] bytes).
    ///
    /// # Errors
    ///
    /// Too short, or not a btrfs superblock.
    pub fn parse(b: &[u8]) -> Result<Self, String> {
        if b.len() < SUPER_LEN {
            return Err("too short for a btrfs superblock".into());
        }
        if &b[0x40..0x48] != MAGIC {
            return Err("no btrfs superblock (wrong magic)".into());
        }
        let mut fsid = [0u8; 16];
        fsid.copy_from_slice(&b[0x20..0x30]);
        let label_raw = &b[0x12b..0x12b + 256];
        let end = label_raw.iter().position(|c| *c == 0).unwrap_or(256);
        let label = String::from_utf8_lossy(&label_raw[..end]).into_owned();
        let incompat = le_u64(b, 0xbc);
        let metadata_uuid = (incompat & INCOMPAT_METADATA_UUID != 0).then(|| {
            let mut m = [0u8; 16];
            m.copy_from_slice(&b[0x23b..0x24b]);
            m
        });
        Ok(Self {
            fsid,
            total_bytes: le_u64(b, 0x70),
            sectorsize: le_u32(b, 0x90),
            label,
            metadata_uuid,
        })
    }

    /// The superblock of the btrfs at `p` (an image file or a device).
    ///
    /// # Errors
    ///
    /// `p` unreadable, too short, or no btrfs.
    pub fn read(p: &Path) -> Result<Self, String> {
        let mut f = std::fs::File::open(p).map_err(|e| format!("{}: {e}", p.display()))?;
        f.seek(SeekFrom::Start(SUPER_AT))
            .map_err(|e| format!("{}: {e}", p.display()))?;
        let mut b = vec![0u8; SUPER_LEN];
        f.read_exact(&mut b)
            .map_err(|e| format!("{}: no superblock ({e})", p.display()))?;
        Self::parse(&b).map_err(|e| format!("{}: {e}", p.display()))
    }
}

/// A UUID as text, `8-4-4-4-12` lowercase hex.
#[must_use]
pub fn uuid_text(u: &[u8; 16]) -> String {
    use std::fmt::Write as _;
    let x = u.iter().fold(String::with_capacity(32), |mut s, v| {
        let _ = write!(s, "{v:02x}");
        s
    });
    format!(
        "{}-{}-{}-{}-{}",
        &x[0..8],
        &x[8..12],
        &x[12..16],
        &x[16..20],
        &x[20..32]
    )
}

/// A random UUID (RFC 9562 version 4) from `bytes`, the kernel's random
/// numbers ([`new_uuid`]): the copy's own file system UUID.
#[must_use]
pub fn uuid_v4(mut bytes: [u8; 16]) -> [u8; 16] {
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    bytes
}

/// A new random UUID for this machine's copy.
///
/// # Errors
///
/// The kernel's random numbers cannot be read.
pub fn new_uuid() -> Result<[u8; 16], String> {
    let mut b = [0u8; 16];
    std::fs::File::open("/dev/urandom")
        .and_then(|mut f| f.read_exact(&mut b))
        .map_err(|e| format!("/dev/urandom: {e}"))?;
    Ok(uuid_v4(b))
}

/// Why the block image is not written (the install then copies files).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Refusal {
    /// The medium has no [`BLOCK`] (a release ISO before S1c, or a fast
    /// one it did not fit).
    Missing,
    /// It is there but the signed manifest does not cover it.
    NotInManifest,
    /// It is not an image step 7 can write as it is.
    NotTheImage(String),
    /// Larger than the partition (or LUKS volume) it would go to.
    TooLarge { image: u64, device: u64 },
}

impl std::fmt::Display for Refusal {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::Missing => write!(f, "this medium carries no block image"),
            Self::NotInManifest => {
                write!(f, "the block image is not in the medium's signed manifest")
            }
            Self::NotTheImage(why) => write!(f, "the block image is not the install's: {why}"),
            Self::TooLarge { image, device } => write!(
                f,
                "the block image ({} MiB) is larger than the partition ({} MiB)",
                image >> 20,
                device >> 20
            ),
        }
    }
}

/// The copy step 7 makes, decided before a byte is written.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    /// The image on the medium, as the live system sees it.
    pub image: PathBuf,
    /// Its size in bytes: what is written.
    pub size: u64,
    /// The SHA-256 the medium's signed manifest gives it.
    pub sha256: [u8; 32],
    /// The image's own file system UUID (the copy's until `btrfstune`).
    pub image_fsid: [u8; 16],
    /// The device's size in bytes: what `resize max` grows it to.
    pub device_size: u64,
}

/// Whether the image (`size` bytes, superblock `sb`, manifest SHA-256
/// `sha256`) may be written to a device of `device_size` bytes.
///
/// # Errors
///
/// The [`Refusal`]: the install then makes its file system and copies
/// files.
pub fn plan(
    image: &Path,
    size: u64,
    sb: &Super,
    sha256: Option<[u8; 32]>,
    device_size: u64,
) -> Result<Plan, Refusal> {
    let sha256 = sha256.ok_or(Refusal::NotInManifest)?;
    let not = |why: String| Err(Refusal::NotTheImage(why));
    if size < SUPER_AT + SUPER_LEN as u64 {
        return not(format!("{size} bytes, too small for a btrfs"));
    }
    if !size.is_multiple_of(SECTOR) {
        return not(format!("{size} bytes, not a whole number of 4 KiB sectors"));
    }
    if u64::from(sb.sectorsize) != SECTOR {
        return not(format!("its sector size is {}", sb.sectorsize));
    }
    if sb.label != crate::root_image::FS_LABEL {
        return not(format!(
            "labelled \"{}\", not {}",
            sb.label,
            crate::root_image::FS_LABEL
        ));
    }
    if sb.total_bytes == 0 || sb.total_bytes > size {
        return not(format!(
            "its file system is {} bytes, the file {size}",
            sb.total_bytes
        ));
    }
    if sb.metadata_uuid.is_some() {
        return not("its UUID was already changed (btrfstune), it is a copy".into());
    }
    if size > device_size {
        return Err(Refusal::TooLarge {
            image: size,
            device: device_size,
        });
    }
    Ok(Plan {
        image: image.to_path_buf(),
        size,
        sha256,
        image_fsid: sb.fsid,
        device_size,
    })
}

/// The writes of a `size`-byte copy, in order: `(offset, length)`, each
/// `chunk` bytes but the last. `size` and `chunk` are whole sectors
/// ([`plan`] and [`CHUNK`]), so every write is too.
#[must_use]
pub fn chunks(size: u64, chunk: usize) -> Vec<(u64, usize)> {
    let step = chunk.max(1) as u64;
    let mut out = Vec::with_capacity(usize::try_from(size.div_ceil(step)).unwrap_or(0));
    let mut at = 0u64;
    while at < size {
        let len = (size - at).min(step);
        out.push((at, usize::try_from(len).unwrap_or(chunk)));
        at += len;
    }
    out
}

/// The size of `p` in bytes: a block device's or a file's (tests).
///
/// # Errors
///
/// `p` cannot be opened or sought.
pub fn device_size(p: &Path) -> Result<u64, String> {
    std::fs::File::open(p)
        .and_then(|mut f| f.seek(SeekFrom::End(0)))
        .map_err(|e| format!("{}: {e}", p.display()))
}

/// Fills `buf` from `r` as far as it goes; the bytes read.
fn fill(r: &mut impl Read, buf: &mut [u8]) -> std::io::Result<usize> {
    let mut n = 0;
    while n < buf.len() {
        match r.read(&mut buf[n..]) {
            Ok(0) => break,
            Ok(k) => n += k,
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(e),
        }
    }
    Ok(n)
}

/// Copies the image to `device` as [`chunks`] says: a reader thread reads
/// the next chunk while this one writes the last, two buffers between
/// them; one `fsync` of the device at the end, none before (ADR 0086 S2).
/// The device is opened for writing only, never created or truncated, and
/// exclusively (`O_EXCL`, audit RX-IN-6): a block device that is mounted or
/// held by another exclusive opener (a mapper, another installer's write)
/// is refused as busy before a byte is written.
/// `progress(done, total)` after each write.
///
/// The image is read once (ADR 0097, audit IC-3): each chunk is hashed as
/// it is handed to the device, and after the sync the SHA-256 of exactly
/// the bytes written must be the medium's manifest's (ADR 0025). A second
/// read could differ from the first (a marginal stick, a USB reset, a
/// medium swapped when the ISO is not in RAM); the bytes handed to the
/// device are the ones checked, never read back from it. When anything fails once writing began, what was
/// written is zeroed again (best effort): nothing unverified is kept, and
/// the install falls back to the file copy (ADR 0088 decision 4).
///
/// # Errors
///
/// A read or a write that fails or comes up short, or bytes that are not
/// as built.
pub fn write(plan: &Plan, device: &Path, progress: &mut dyn FnMut(u64, u64)) -> Result<(), String> {
    let mut src =
        std::fs::File::open(&plan.image).map_err(|e| format!("{}: {e}", plan.image.display()))?;
    let mut dst = std::fs::OpenOptions::new()
        .write(true)
        .custom_flags(rustix::fs::OFlags::EXCL.bits().cast_signed())
        .open(device)
        .map_err(|e| format!("{}: {e}", device.display()))?;
    let mut written = 0u64;
    let r = copy(plan, &mut src, &mut dst, device, &mut written, progress);
    if r.is_err() && written > 0 {
        let _ = zero(&mut dst, written);
    }
    r
}

/// [`write`]'s copy and check; `written` counts the bytes handed to the
/// device so far.
fn copy(
    plan: &Plan,
    src: &mut std::fs::File,
    dst: &mut std::fs::File,
    device: &Path,
    written: &mut u64,
    progress: &mut dyn FnMut(u64, u64),
) -> Result<(), String> {
    let list = chunks(plan.size, CHUNK);
    let (full_tx, full_rx) = std::sync::mpsc::sync_channel::<Result<Vec<u8>, String>>(1);
    let (empty_tx, empty_rx) = std::sync::mpsc::sync_channel::<Vec<u8>>(2);
    for _ in 0..2 {
        let _ = empty_tx.send(vec![0u8; CHUNK]);
    }
    let image = plan.image.clone();
    let mut h = Sha256::new();
    std::thread::scope(|scope| {
        let reading = &list;
        scope.spawn(move || {
            for (_, len) in reading {
                let Ok(mut buf) = empty_rx.recv() else { return };
                buf.resize(*len, 0);
                let r = match fill(src, &mut buf) {
                    Ok(n) if n == *len => Ok(buf),
                    Ok(n) => Err(format!(
                        "{}: ended {n} bytes into a {len}-byte read",
                        image.display()
                    )),
                    Err(e) => Err(format!("{}: {e}", image.display())),
                };
                let stop = r.is_err();
                if full_tx.send(r).is_err() || stop {
                    return;
                }
            }
        });
        for (at, len) in &list {
            let buf = full_rx
                .recv()
                .map_err(|_| "the image's reader stopped".to_owned())??;
            debug_assert_eq!(buf.len(), *len);
            h.update(&buf);
            *written += *len as u64;
            dst.write_all(&buf)
                .map_err(|e| format!("{} at byte {at}: {e}", device.display()))?;
            progress(*written, plan.size);
            // Back to the reader; it may have ended already.
            let _ = empty_tx.send(buf);
        }
        drop(empty_tx);
        Ok::<(), String>(())
    })?;
    dst.sync_all()
        .map_err(|e| format!("{}: sync: {e}", device.display()))?;
    let got: [u8; 32] = h.finalize().into();
    if got != plan.sha256 {
        return Err(format!(
            "{} is not as built: the {} bytes written differ from the medium's manifest (SHA-256), so they are not kept",
            plan.image.display(),
            plan.size
        ));
    }
    Ok(())
}

/// The first `len` bytes of `dst` zeroed again, synced.
fn zero(dst: &mut std::fs::File, len: u64) -> std::io::Result<()> {
    dst.seek(SeekFrom::Start(0))?;
    let buf = vec![0u8; CHUNK];
    let mut at = 0u64;
    while at < len {
        let n = usize::try_from((len - at).min(CHUNK as u64)).unwrap_or(CHUNK);
        dst.write_all(&buf[..n])?;
        at += n as u64;
    }
    dst.sync_all()
}

/// One command of [`after_write`]: the program and its arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Command {
    pub program: &'static str,
    pub args: Vec<String>,
}

/// What follows the copy, in order, around the subvolumes' mount (which
/// the install makes as for a file system of its own):
///
/// * `before_mount`: `btrfstune -M NEW device`: the copy's own file system
///   UUID, the superblock only (the image's stays in its metadata as
///   `metadata_uuid`); never `-U`, which rewrites every metadata block.
/// * `after_mount`: `btrfs filesystem resize max MOUNT`: the file system
///   grows to the whole partition; then `btrfs balance start
///   -mconvert=dup,soft MOUNT`: the image's metadata (and system) chunks
///   are `single` (ADR 0090, [`crate::root_image::PROFILE`]) and become
///   `DUP`, as step 4's own `mkfs.btrfs` makes them; `soft` leaves chunks
///   that are `DUP` already. Only metadata is rewritten (about 1 KiB a
///   file), never data.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AfterWrite {
    pub before_mount: Vec<Command>,
    pub after_mount: Vec<Command>,
}

/// [`AfterWrite`] for `device` (the partition or `/dev/mapper/...`),
/// mounted at `mnt`, given the UUID `new`.
#[must_use]
pub fn after_write(device: &str, mnt: &str, new: &[u8; 16]) -> AfterWrite {
    AfterWrite {
        before_mount: vec![Command {
            program: "btrfstune",
            args: vec!["-M".into(), uuid_text(new), device.into()],
        }],
        after_mount: vec![
            Command {
                program: "btrfs",
                args: vec![
                    "filesystem".into(),
                    "resize".into(),
                    "max".into(),
                    mnt.into(),
                ],
            },
            Command {
                program: "btrfs",
                args: vec![
                    "balance".into(),
                    "start".into(),
                    METADATA_DUP.into(),
                    mnt.into(),
                ],
            },
        ],
    }
}

/// The balance filter that makes the copy's metadata `DUP` (system chunks
/// follow metadata), only where it is not already.
pub const METADATA_DUP: &str = "-mconvert=dup,soft";

/// Whether `device`, after `btrfstune`, is the copy made its own: the same
/// file system as the image (its metadata UUID is the image's), its own
/// UUID `new`.
///
/// # Errors
///
/// Says what is not so.
pub fn check_own(device: &Path, plan: &Plan, new: &[u8; 16]) -> Result<Super, String> {
    let sb = Super::read(device)?;
    if sb.fsid != *new {
        return Err(format!(
            "its file system UUID is {}, not the new {}",
            uuid_text(&sb.fsid),
            uuid_text(new)
        ));
    }
    if sb.metadata_uuid != Some(plan.image_fsid) {
        return Err(format!(
            "its metadata UUID is not the image's {}",
            uuid_text(&plan.image_fsid)
        ));
    }
    Ok(sb)
}

/// Images for tests, here and in the install's steps.
#[cfg(test)]
pub(crate) mod fixture {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its fixture cannot be made"
    )]
    use super::{BLOCK, MAGIC, SUPER_AT, SUPER_LEN};
    use std::path::{Path, PathBuf};

    /// A superblock as mkfs.btrfs 7.3 writes it (offsets checked against
    /// `btrfs inspect-internal dump-super`), with `label`.
    pub fn superblock(fsid: [u8; 16], total: u64, label: &str) -> Vec<u8> {
        let mut b = vec![0u8; SUPER_LEN];
        b[0x20..0x30].copy_from_slice(&fsid);
        b[0x40..0x48].copy_from_slice(MAGIC);
        b[0x70..0x78].copy_from_slice(&total.to_le_bytes());
        b[0x90..0x94].copy_from_slice(&4096u32.to_le_bytes());
        b[0xbc..0xc4].copy_from_slice(&INCOMPAT.to_le_bytes());
        b[0x12b..0x12b + label.len()].copy_from_slice(label.as_bytes());
        b
    }

    /// An image file of `size` bytes with that superblock, its bytes a
    /// pattern so a copy can be compared.
    pub fn image(dir: &Path, size: u64, fsid: [u8; 16]) -> PathBuf {
        let p = dir.join(BLOCK);
        let mut data: Vec<u8> = (0..size).map(|i| (i % 251) as u8).collect();
        let sb = superblock(fsid, size, "simurvan");
        let at = usize::try_from(SUPER_AT).expect("fits");
        data[at..at + SUPER_LEN].copy_from_slice(&sb);
        std::fs::write(&p, data).expect("fixture");
        p
    }

    /// The incompat flags [`superblock`] writes, and the bit that marks
    /// a changed UUID, for a test that plays `btrfstune -M`.
    pub const INCOMPAT: u64 = 0x361;

    /// What `btrfstune -M new` does to the btrfs at `p`: `new` becomes its
    /// file system UUID, the old one its metadata UUID.
    pub fn tune(p: &Path, new: [u8; 16]) {
        let mut data = std::fs::read(p).expect("fixture");
        let at = usize::try_from(SUPER_AT).expect("fits");
        let mut old = [0u8; 16];
        old.copy_from_slice(&data[at + 0x20..at + 0x30]);
        data[at + 0x20..at + 0x30].copy_from_slice(&new);
        data[at + 0xbc..at + 0xc4]
            .copy_from_slice(&(INCOMPAT | super::INCOMPAT_METADATA_UUID).to_le_bytes());
        data[at + 0x23b..at + 0x24b].copy_from_slice(&old);
        std::fs::write(p, data).expect("fixture");
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::fixture::{image, superblock, tune};
    use super::*;

    fn sha(p: &Path) -> [u8; 32] {
        Sha256::digest(std::fs::read(p).expect("fixture")).into()
    }

    const FS: [u8; 16] = [7; 16];

    #[test]
    fn the_superblock_is_read_as_mkfs_writes_it() {
        let s = Super::parse(&superblock(FS, 1 << 30, "simurvan")).expect("parsed");
        assert_eq!(s.fsid, FS);
        assert_eq!(s.total_bytes, 1 << 30);
        assert_eq!(s.sectorsize, 4096);
        assert_eq!(s.label, "simurvan");
        assert_eq!(s.metadata_uuid, None);
        let mut b = superblock(FS, 1, "x");
        b[0x40] = b'X';
        assert!(Super::parse(&b).expect_err("refused").contains("magic"));
        assert!(Super::parse(&b[..100]).is_err());
    }

    #[test]
    fn btrfstunes_metadata_uuid_is_seen() {
        let mut b = superblock([9; 16], 1 << 20, "simurvan");
        b[0xbc..0xc4].copy_from_slice(&(0x361u64 | INCOMPAT_METADATA_UUID).to_le_bytes());
        b[0x23b..0x24b].copy_from_slice(&FS);
        let s = Super::parse(&b).expect("parsed");
        assert_eq!(s.fsid, [9; 16]);
        assert_eq!(s.metadata_uuid, Some(FS));
    }

    fn sb(total: u64) -> Super {
        Super::parse(&superblock(FS, total, "simurvan")).expect("parsed")
    }

    #[test]
    fn the_plan_takes_a_whole_image_that_fits() {
        let size = 64 << 20;
        let p = plan(
            Path::new("/m/root.btrfs"),
            size,
            &sb(size),
            Some([1; 32]),
            1 << 30,
        )
        .expect("planned");
        assert_eq!(p.size, size);
        assert_eq!(p.device_size, 1 << 30);
        assert_eq!(p.image_fsid, FS);
        // Exactly the partition's size is enough.
        assert!(plan(Path::new("/m"), size, &sb(size), Some([1; 32]), size).is_ok());
    }

    #[test]
    fn the_plan_refuses_with_the_reason_the_fallback_says() {
        let size = 64 << 20;
        let p = Path::new("/m/root.btrfs");
        assert_eq!(
            plan(p, size, &sb(size), None, 1 << 30),
            Err(Refusal::NotInManifest)
        );
        assert_eq!(
            plan(p, size, &sb(size), Some([1; 32]), size - SECTOR),
            Err(Refusal::TooLarge {
                image: size,
                device: size - SECTOR
            })
        );
        let not = |r: Result<Plan, Refusal>, want: &str| {
            assert!(
                matches!(&r, Err(Refusal::NotTheImage(why)) if why.contains(want)),
                "{want}: {r:?}"
            );
        };
        not(
            plan(p, size + 1, &sb(size), Some([1; 32]), 1 << 30),
            "4 KiB",
        );
        not(
            plan(p, 4096, &sb(4096), Some([1; 32]), 1 << 30),
            "too small",
        );
        not(
            plan(p, size, &sb(size + SECTOR), Some([1; 32]), 1 << 30),
            "file system is",
        );
        let other = Super {
            label: "other".into(),
            ..sb(size)
        };
        not(plan(p, size, &other, Some([1; 32]), 1 << 30), "labelled");
        let sixteen = Super {
            sectorsize: 16384,
            ..sb(size)
        };
        not(
            plan(p, size, &sixteen, Some([1; 32]), 1 << 30),
            "sector size",
        );
        let copy = Super {
            metadata_uuid: Some([3; 16]),
            ..sb(size)
        };
        not(plan(p, size, &copy, Some([1; 32]), 1 << 30), "a copy");
        assert!(Refusal::Missing.to_string().contains("no block image"));
    }

    #[test]
    fn the_writes_cover_the_image_once_in_order_in_whole_sectors() {
        let size = 3 * (CHUNK as u64) + 5 * SECTOR;
        let c = chunks(size, CHUNK);
        assert_eq!(c.len(), 4);
        let mut at = 0u64;
        for (off, len) in &c {
            assert_eq!(*off, at, "in order, no gap, no overlap");
            assert_eq!(*len as u64 % SECTOR, 0, "whole sectors");
            assert!(*len <= CHUNK);
            at += *len as u64;
        }
        assert_eq!(at, size);
        assert_eq!(c[3], (3 * CHUNK as u64, 5 * 4096));
        assert_eq!(chunks(CHUNK as u64, CHUNK), vec![(0, CHUNK)]);
        assert_eq!(chunks(0, CHUNK), Vec::<(u64, usize)>::new());
    }

    /// ADR 0097 (audit IC-3): the bytes handed to the device are the ones
    /// held to the manifest, in the one read the write makes; an image not
    /// as built is refused and nothing of it stays on the device.
    #[test]
    fn write_checks_the_bytes_it_wrote_against_the_manifest() {
        let t = tempfile::tempdir().expect("fixture");
        let size = 2 * SECTOR + SUPER_AT;
        let img = image(t.path(), size, FS);
        let dev = t.path().join("vda2");
        let dev_size = 2 * size;
        let fill = |b: u8| {
            std::fs::write(&dev, vec![b; usize::try_from(dev_size).expect("fits")])
                .expect("fixture");
        };
        fill(0xee);
        let mut p = plan(&img, size, &sb(size), Some(sha(&img)), dev_size).expect("planned");
        let mut seen = 0;
        write(&p, &dev, &mut |d, total| {
            assert_eq!(total, size);
            seen = d;
        })
        .expect("as built");
        assert_eq!(seen, size);
        fill(0xee);
        p.sha256[0] ^= 1;
        let r = write(&p, &dev, &mut |_, _| {});
        assert!(
            r.as_ref().is_err_and(|e| e.contains("not as built")),
            "{r:?}"
        );
        let got = std::fs::read(&dev).expect("fixture");
        let n = usize::try_from(size).expect("fits");
        assert!(
            got[..n].iter().all(|b| *b == 0),
            "nothing unverified is kept"
        );
        assert!(got[n..].iter().all(|b| *b == 0xee), "nothing past it");
        assert!(Super::read(&dev).is_err(), "no btrfs is left to mount");
        // Shorter than planned (the medium changed under it).
        p.sha256[0] ^= 1;
        let p2 = Plan {
            size: size + SECTOR,
            ..p.clone()
        };
        fill(0xee);
        assert!(write(&p2, &dev, &mut |_, _| {}).is_err());
    }

    #[test]
    fn write_copies_every_byte_without_truncating_the_device() {
        let t = tempfile::tempdir().expect("fixture");
        let size = SUPER_AT + 3 * SECTOR;
        let img = image(t.path(), size, FS);
        let dev = t.path().join("vda2");
        let dev_size = 4 * size;
        std::fs::write(&dev, vec![0xeeu8; usize::try_from(dev_size).expect("fits")])
            .expect("fixture");
        let p = plan(
            &img,
            size,
            &sb(size),
            Some(sha(&img)),
            device_size(&dev).expect("size"),
        )
        .expect("planned");
        assert_eq!(p.device_size, dev_size);
        let mut last = 0;
        write(&p, &dev, &mut |d, _| last = d).expect("written");
        assert_eq!(last, size);
        let got = std::fs::read(&dev).expect("fixture");
        assert_eq!(got.len() as u64, dev_size, "the device keeps its size");
        let want = std::fs::read(&img).expect("fixture");
        let n = usize::try_from(size).expect("fits");
        assert_eq!(&got[..n], &want[..]);
        assert!(
            got[n..].iter().all(|b| *b == 0xee),
            "nothing past the image"
        );
        assert_eq!(Super::read(&dev).expect("btrfs").fsid, FS);
    }

    #[test]
    fn write_fails_on_an_image_shorter_than_planned_and_never_makes_a_device() {
        let t = tempfile::tempdir().expect("fixture");
        let size = SUPER_AT + SECTOR;
        let img = image(t.path(), size, FS);
        let dev = t.path().join("vda2");
        std::fs::write(&dev, vec![0u8; 1 << 20]).expect("fixture");
        let p = Plan {
            image: img.clone(),
            size: size + SECTOR,
            sha256: [0; 32],
            image_fsid: FS,
            device_size: 1 << 20,
        };
        assert!(write(&p, &dev, &mut |_, _| {}).is_err());
        let gone = t.path().join("nothing");
        assert!(write(&p, &gone, &mut |_, _| {}).is_err());
        assert!(!gone.exists(), "a missing device is not created");
    }

    #[test]
    fn after_the_write_the_uuid_changes_before_the_mount_and_it_grows_after() {
        let new = uuid_v4([0xab; 16]);
        let a = after_write("/dev/mapper/simurvan", "/mnt", &new);
        assert_eq!(
            a.before_mount,
            vec![Command {
                program: "btrfstune",
                args: vec![
                    "-M".into(),
                    "abababab-abab-4bab-abab-abababababab".into(),
                    "/dev/mapper/simurvan".into()
                ],
            }]
        );
        // -M (or -m) changes the superblock only; -u/-U rewrite every
        // metadata block.
        assert!(
            !a.before_mount
                .iter()
                .any(|c| c.args.iter().any(|x| x == "-U" || x == "-u"))
        );
        assert_eq!(
            a.after_mount,
            vec![
                Command {
                    program: "btrfs",
                    args: vec![
                        "filesystem".into(),
                        "resize".into(),
                        "max".into(),
                        "/mnt".into()
                    ],
                },
                // ADR 0090: the image's single metadata made DUP again,
                // after the grow (room to write it), metadata only.
                Command {
                    program: "btrfs",
                    args: vec![
                        "balance".into(),
                        "start".into(),
                        "-mconvert=dup,soft".into(),
                        "/mnt".into()
                    ],
                },
            ]
        );
        assert!(
            !a.after_mount
                .iter()
                .any(|c| c.args.iter().any(|x| x.starts_with("-d") || x == "-f")),
            "no data rewritten, nothing forced"
        );
    }

    #[test]
    fn uuids_are_version_4_and_text_as_blkid_prints_them() {
        let u = uuid_v4([0xff; 16]);
        let s = uuid_text(&u);
        assert_eq!(s.len(), 36);
        assert_eq!(s.as_bytes()[14], b'4');
        assert!(matches!(s.as_bytes()[19], b'8' | b'9' | b'a' | b'b'), "{s}");
        assert_eq!(
            uuid_text(&[0x20; 16]),
            "20202020-2020-2020-2020-202020202020"
        );
        let a = new_uuid().expect("random");
        assert_ne!(a, new_uuid().expect("random"));
    }

    #[test]
    fn check_own_wants_the_new_uuid_and_the_images_metadata() {
        let t = tempfile::tempdir().expect("fixture");
        let size = SUPER_AT + SECTOR;
        let img = image(t.path(), size, FS);
        let p = plan(&img, size, &sb(size), Some(sha(&img)), 1 << 30).expect("planned");
        let new = uuid_v4([5; 16]);
        // Not tuned yet: refused.
        assert!(check_own(&img, &p, &new).is_err());
        tune(&img, new);
        let s = check_own(&img, &p, &new).expect("its own");
        assert_eq!(s.metadata_uuid, Some(FS));
        assert!(check_own(&img, &p, &uuid_v4([6; 16])).is_err());
    }
}
