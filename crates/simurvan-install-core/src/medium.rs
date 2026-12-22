//! The boot medium checks itself before any disk is touched (ADR 0025,
//! decision 1, as ADR 0146 words it): an integrity check, which says
//! whether the medium is still as it was built and which key signed it.
//!
//! `iso/build.sh` writes [`MANIFEST`] on the medium: the SHA-256 of every
//! file of the ISO 9660 tree but its own two, in `sha256sum`'s format, and
//! [`SIGNATURE`], a detached signature of it by the key whose public half
//! the live system carries at [`KEYRING`]. On the live system
//! `simurvan-installer --medium-check` (the `simurvan-medium-check`
//! service) checks the signature with `gpgv`, then streams every file
//! against the manifest, and keeps the [`Verdict`] in [`STATE`] for the
//! session. The installer's *Install* step waits for a good verdict; a bad
//! one names the file, and nothing is written to any disk.
//!
//! What it does not prove (ADR 0146): that the medium is Simurvan's. The
//! key, the manifest and this program are all on the medium, so whoever
//! rebuilds an ISO can sign it with a key of their own, and a development
//! or pull request ISO is signed with a throwaway key. The verdict says
//! which: [`Signer::Release`] only when gpgv's `VALIDSIG` names
//! [`RELEASE_PRIMARY_FPR`], Simurvan's release key, compiled in here, as
//! the primary of the key that signed; any other good signature is
//! [`Signer::Other`], shown as a warning and still installable. A medium
//! someone rebuilt can change this program too, so even
//! [`Signer::Release`] is only as true as the medium; that the ISO is
//! Simurvan's is proved before it is written, by checking its `.sig`
//! against the release key out of band (`docs/INSTALL.md`).
//!
//! Where the medium is: archiso leaves it mounted at [`BOOTMNT`], except
//! when it copied the root image to RAM (`copytoram`, the default on a USB
//! stick with enough memory) and unmounted it. Then the medium is the
//! device the initramfs found ([`DEVICE_RECORD`]; else archiso's
//! `archisosearchuuid`, `archisolabel` or `archisodevice` on the kernel
//! command line), mounted read-only for the check and unmounted after it;
//! the root image is checked as the copy in RAM, which is what the live
//! system and the install read. An ISO kept as a file on a stick (Ventoy,
//! every multiboot stick) was a loop device in the initramfs, and
//! archiso's `umount -d` let that loop go with the medium: the record then
//! also names the file, which is attached again read-only and proved to
//! be this boot's ISO before it is read (ADR 0175).
//!
//! One file is not on the medium byte for byte as built: xorriso writes
//! an El Torito boot information table (`-boot-info-table`, bytes 8 to 63)
//! into the BIOS boot image ([`BOOT_INFO_TABLE_FILES`]) as it makes the
//! ISO. For that file the manifest's SHA-256 is of its bytes with those 56
//! zeroed, and the check also proves the table xorriso wrote: the primary
//! volume descriptor at sector 16, the file's length, the checksum of
//! every 32-bit word after the table, and 40 reserved zero bytes. So
//! every byte of it is still accounted for; only the image's own sector
//! number is taken as written.
//!
//! `simurvan.medium_check=off` on the kernel command line turns the check
//! off (a developer booting a modified ISO); the verdict then says so, and
//! the release ISO never sets it.

use sha2::{Digest, Sha256};
use simurvan_system::{Arch, Exec, Machine};
use std::io::Read as _;
use std::path::{Path, PathBuf};

/// The verdict of this session, `key=value` lines ([`Verdict::render`]).
pub const STATE: &str = "/run/simurvan/medium";
/// The public key the manifest must be signed by, as `gpgv` reads it
/// (binary, from `gpg --export`). Inside the live root image, which the
/// manifest itself covers: so it shows the medium is intact and which key
/// signed it, never that the key is Simurvan's ([`RELEASE_PRIMARY_FPR`]
/// says that).
pub const KEYRING: &str = "/usr/local/share/simurvan/medium/key.gpg";
/// Simurvan's release key ("Simurvan Release"), its primary's whole
/// fingerprint: the key whose signing subkey signs a release ISO's medium
/// manifest (ADR 0145, ADR 0146). The same as `RELEASE_PRIMARY_FPR` in
/// `packaging/repo.conf` and the fingerprint `docs/INSTALL.md` gives
/// (a test holds all three together). Compiled in, so a medium's own
/// keyring cannot change what counts as the release key.
pub const RELEASE_PRIMARY_FPR: &str = "8D349A107C5C2F7E9AB34F84F48E38ABAE38252A";
/// The manifest, relative to the medium's root.
pub const MANIFEST: &str = "simurvan/medium.sha256";
/// Its detached signature, relative to the medium's root.
pub const SIGNATURE: &str = "simurvan/medium.sha256.sig";
/// On the installed system: the verdict it was installed with.
pub const INSTALLED_RECORD: &str = "/var/log/simurvan/medium.txt";
/// On the kernel command line: no check (developers only).
pub const OFF: &str = "simurvan.medium_check=off";
/// The live root image every manifest must cover: the install reads it.
/// archiso puts it under `arch/<architecture>` ([`Arch::archiso_dir`]):
/// the live system's own, which is the machine being installed.
#[must_use]
pub fn root_image(arch: Arch) -> String {
    format!("{}/airootfs.sfs", arch.archiso_dir())
}

/// ADR 0089: on a medium that carries the block image, the live root
/// stands on it, and [`root_image`] is only the live system's own layer
/// over it. This file says so (`simurvan/image/root.btrfs @`: the image
/// and its subvolume the live initramfs mounts under the layer).
#[must_use]
pub fn live_layer(arch: Arch) -> String {
    format!("{}/airootfs.layer", arch.archiso_dir())
}
/// Where archiso mounts the medium (unmounted again after `copytoram`).
pub const BOOTMNT: &str = "/run/archiso/bootmnt";
/// archiso's copy of the root image in RAM (`copytoram`).
pub const RAM_COPY: &str = "/run/archiso/copytoram";
/// Where the check mounts the medium itself when archiso did not leave it.
pub const OWN_MOUNT: &str = "/run/simurvan/medium-mnt";
/// The medium's device as the initramfs found it (its `simurvan-medium`
/// hook): Ventoy's mapper and an ISO file's loop device included, which no
/// kernel parameter can name. Its path, then its `MAJOR:MINOR`, then, for
/// an ISO kept as a file, that file's path under [`HOST_MOUNT`] (ADR 0175;
/// an empty or missing third line: the medium is a device of its own).
pub const DEVICE_RECORD: &str = "/run/simurvan/medium-device";
/// Where the initramfs keeps, read-only for the whole boot, the partition
/// holding an ISO kept as a file (its `simurvan-medium` hook, step 3).
pub const HOST_MOUNT: &str = "/run/simurvan/host";

/// Boot images into which xorriso writes an El Torito boot information
/// table (archiso's `bios.syslinux` boot mode).
pub const BOOT_INFO_TABLE_FILES: &[&str] = &["boot/syslinux/isolinux.bin"];
/// Where the boot information table sits in its boot image.
const BOOT_INFO_TABLE: std::ops::Range<usize> = 8..64;
/// No boot image is bigger (El Torito's no-emulation load is far smaller).
const BOOT_IMAGE_MAX: u64 = 1 << 20;

const BUF: usize = 1 << 20;

/// One file of the medium: its SHA-256 and its path from the medium's root.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Entry {
    pub sha256: [u8; 32],
    pub path: String,
}

/// What the medium must hold, from [`MANIFEST`].
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Manifest {
    pub entries: Vec<Entry>,
}

impl Manifest {
    /// `sha256sum` lines: 64 lowercase hex digits, two spaces, a relative
    /// path. Refused: anything else (escaped names, binary mode, absolute
    /// paths, `.` or `..` components, a path twice), and a manifest that
    /// does not cover the live root image of an `arch` medium
    /// ([`root_image`]).
    ///
    /// # Errors
    ///
    /// Names the first line that is not acceptable.
    pub fn parse(arch: Arch, text: &str) -> Result<Self, String> {
        let mut entries: Vec<Entry> = Vec::new();
        for (n, line) in text.lines().enumerate() {
            let at = |why: &str| format!("manifest line {}: {why}", n + 1);
            let (hex, path) = line
                .split_once("  ")
                .ok_or_else(|| at("not `<sha256>  <path>`"))?;
            let sha256 = parse_hex(hex).ok_or_else(|| at("not a SHA-256"))?;
            if !path_ok(path) {
                return Err(at("not a plain relative path"));
            }
            if entries.iter().any(|e| e.path == path) {
                return Err(at("a path named twice"));
            }
            entries.push(Entry {
                sha256,
                path: path.to_owned(),
            });
        }
        let root_image = root_image(arch);
        if !entries.iter().any(|e| e.path == root_image) {
            return Err(format!("the manifest does not cover {root_image}"));
        }
        Ok(Self { entries })
    }
}

fn parse_hex(s: &str) -> Option<[u8; 32]> {
    if s.len() != 64 || !s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(s.get(2 * i..2 * i + 2)?, 16).ok()?;
    }
    Some(out)
}

fn path_ok(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('/')
        && !p.starts_with('*')
        && !p.contains('\\')
        && !p.chars().any(char::is_control)
        && p.split('/').all(|c| !matches!(c, "" | "." | ".."))
}

fn hex(b: &[u8]) -> String {
    use std::fmt::Write as _;
    b.iter()
        .fold(String::with_capacity(b.len() * 2), |mut s, x| {
            let _ = write!(s, "{x:02x}");
            s
        })
}

/// Which key made the manifest's good signature (ADR 0146).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Signer {
    /// Simurvan's release key, [`RELEASE_PRIMARY_FPR`]: the primary that
    /// gpgv's `VALIDSIG` names, or the key itself.
    Release,
    /// Any other key: a development or pull request ISO's throwaway key,
    /// or the key of whoever built this ISO. The medium is intact as that
    /// key signed it, and nothing more is known.
    Other,
}

impl Signer {
    /// The key whose primary fingerprint is `primary`: the release key
    /// only for exactly [`RELEASE_PRIMARY_FPR`], all 40 digits (never a
    /// short or long key ID, never a prefix).
    #[must_use]
    pub fn of(primary: &str) -> Self {
        if primary == RELEASE_PRIMARY_FPR {
            Self::Release
        } else {
            Self::Other
        }
    }

    fn as_str(self) -> &'static str {
        match self {
            Self::Release => "release",
            Self::Other => "other",
        }
    }
}

/// Where the check stands, as the installer shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Verdict {
    /// Reading the medium: `done` of `total` bytes.
    Checking { done: u64, total: u64 },
    /// Every file as built, the manifest signed by `key` (the signing
    /// key's primary fingerprint), which is or is not the release key.
    Good {
        key: String,
        signer: Signer,
        files: usize,
    },
    /// A file differs, is missing or cannot be read, or the manifest's
    /// signature does not verify: `file` names what, `detail` why.
    Bad { file: String, detail: String },
    /// `simurvan.medium_check=off` was on the kernel command line.
    Off,
    /// The check could not run (no medium found, no manifest): `detail`.
    Unavailable { detail: String },
}

impl Verdict {
    /// Whether the install may begin.
    pub fn allows_install(&self) -> bool {
        matches!(self, Self::Good { .. } | Self::Off)
    }

    /// Whether the medium is good and its manifest signed by Simurvan's
    /// release key ([`Signer::Release`]).
    pub fn is_release(&self) -> bool {
        matches!(
            self,
            Self::Good {
                signer: Signer::Release,
                ..
            }
        )
    }

    /// Whether the check is over (the verdict will not change).
    pub fn is_final(&self) -> bool {
        !matches!(self, Self::Checking { .. })
    }

    /// The verdict in a few words, for the interface and the logs.
    pub fn summary(&self) -> String {
        match self {
            Self::Checking { done, total } => {
                format!("checking the install medium: {}%", percent(*done, *total))
            }
            Self::Good {
                key,
                signer: Signer::Release,
                files,
            } => format!(
                "the install medium is as built: {files} files, signed by Simurvan's release key {key}"
            ),
            Self::Good {
                key,
                signer: Signer::Other,
                files,
            } => format!(
                "the install medium is as built: {files} files, but signed by {key}, which is not Simurvan's release key: a development build, or one someone else made"
            ),
            Self::Bad { file, detail } => format!(
                "the install medium is damaged: {file} {detail}. Write the ISO to the stick again"
            ),
            Self::Off => format!("the install medium was not checked ({OFF})"),
            Self::Unavailable { detail } => format!(
                "the install medium could not be checked: {detail}. Restart from the stick; if this stays, write the ISO to it again"
            ),
        }
    }

    /// `key=value` lines, [`STATE`]'s format.
    pub fn render(&self) -> String {
        match self {
            Self::Checking { done, total } => {
                format!("state=checking\ndone={done}\ntotal={total}\n")
            }
            Self::Good { key, signer, files } => format!(
                "state=good\nkey={key}\nsigner={}\nfiles={files}\n",
                signer.as_str()
            ),
            Self::Bad { file, detail } => {
                format!(
                    "state=bad\nfile={}\ndetail={}\n",
                    one_line(file),
                    one_line(detail)
                )
            }
            Self::Off => "state=off\n".into(),
            Self::Unavailable { detail } => {
                format!("state=unavailable\ndetail={}\n", one_line(detail))
            }
        }
    }

    /// Read back what [`Verdict::render`] wrote.
    pub fn parse(text: &str) -> Option<Self> {
        let get = |k: &str| {
            text.lines()
                .find_map(|l| l.strip_prefix(k)?.strip_prefix('='))
                .map(str::to_owned)
        };
        let num = |k: &str| get(k)?.parse::<u64>().ok();
        Some(match get("state")?.as_str() {
            "checking" => Self::Checking {
                done: num("done")?,
                total: num("total")?,
            },
            "good" => {
                let key = get("key")?;
                // The release key by name and by fingerprint, or not at
                // all: a record from before ADR 0146 is another key's.
                let signer = if get("signer").as_deref() == Some("release") {
                    Signer::of(&key)
                } else {
                    Signer::Other
                };
                Self::Good {
                    key,
                    signer,
                    files: usize::try_from(num("files")?).ok()?,
                }
            }
            "bad" => Self::Bad {
                file: get("file")?,
                detail: get("detail")?,
            },
            "off" => Self::Off,
            "unavailable" => Self::Unavailable {
                detail: get("detail")?,
            },
            _ => return None,
        })
    }
}

fn one_line(s: &str) -> String {
    s.replace(['\n', '\r'], " ")
}

fn percent(done: u64, total: u64) -> u64 {
    if total == 0 {
        0
    } else {
        (u128::from(done.min(total)) * 100 / u128::from(total))
            .try_into()
            .unwrap_or(100)
    }
}

/// The verdict of this session; [`Verdict::Checking`] at 0 while the
/// service has not written one yet.
pub fn current<E: Exec>(m: &Machine<E>) -> Verdict {
    std::fs::read_to_string(m.path(STATE))
        .ok()
        .and_then(|t| Verdict::parse(&t))
        .unwrap_or(Verdict::Checking { done: 0, total: 0 })
}

/// How long the installer waits for the service's first word before it
/// says the check is not running.
pub const START_GRACE: std::time::Duration = std::time::Duration::from_secs(60);

/// How long a check that has begun may go without a new word in [`STATE`]
/// before the installer takes it as stopped (audit RX-IN-2, ADR 0156). It
/// writes one at least every 64 MiB, so this is a stalled read (a failing
/// stick, a device that stopped answering), not a slow one.
pub const SILENCE: std::time::Duration = std::time::Duration::from_secs(5 * 60);

/// The check as the installer sees it over time: [`current`], except that a
/// check that never starts ([`START_GRACE`]), whose word cannot be read, or
/// that falls silent while checking ([`SILENCE`]) is
/// [`Verdict::Unavailable`], never a wait without end (audit RX-IN-2).
#[derive(Debug)]
pub struct Watch {
    since: std::time::Instant,
    /// The last word read while checking, and when it was first read.
    word: Option<(String, std::time::Instant)>,
}

impl Watch {
    /// A watch that began at `since`.
    pub fn new(since: std::time::Instant) -> Self {
        Self { since, word: None }
    }

    /// The verdict at `now`.
    pub fn verdict<E: Exec>(&mut self, m: &Machine<E>, now: std::time::Instant) -> Verdict {
        let unavailable = |why: &str| Verdict::Unavailable {
            detail: format!("{why} (systemctl status simurvan-medium-check)"),
        };
        let Ok(text) = std::fs::read_to_string(m.path(STATE)) else {
            return if now.saturating_duration_since(self.since) >= START_GRACE {
                unavailable("the check did not start")
            } else {
                Verdict::Checking { done: 0, total: 0 }
            };
        };
        let Some(v) = Verdict::parse(&text) else {
            return unavailable(&format!("its word in {STATE} cannot be read"));
        };
        if v.is_final() {
            return v;
        }
        let first_read = match &self.word {
            Some((last, at)) if *last == text => *at,
            _ => {
                self.word = Some((text, now));
                now
            }
        };
        if now.saturating_duration_since(first_read) >= SILENCE {
            return unavailable(&format!(
                "the check stopped: no word from it for {} minutes",
                SILENCE.as_secs() / 60
            ));
        }
        v
    }
}

/// The service's last step (`ExecStopPost=`), however its check ended: a
/// check that ended before its verdict (killed, out of memory) leaves
/// [`Verdict::Unavailable`] naming `result` (systemd's `$SERVICE_RESULT`),
/// never [`Verdict::Checking`] for good (audit RX-IN-2). A verdict already
/// written stays.
///
/// # Errors
///
/// Fails when [`STATE`] cannot be written.
pub fn stopped<E: Exec>(m: &Machine<E>, result: &str) -> Result<(), String> {
    if current(m).is_final() {
        return Ok(());
    }
    publish(
        m,
        &Verdict::Unavailable {
            detail: format!(
                "the check ended before its verdict ({result}; journalctl -u simurvan-medium-check)"
            ),
        },
    )
}

/// Write the verdict so a reader never sees half of it.
///
/// # Errors
///
/// Fails when [`STATE`] cannot be written.
pub fn publish<E: Exec>(m: &Machine<E>, v: &Verdict) -> Result<(), String> {
    let path = m.path(STATE);
    let dir = path.parent().unwrap_or(Path::new("/"));
    std::fs::create_dir_all(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    let tmp = dir.join(".medium.tmp");
    std::fs::write(&tmp, v.render()).map_err(|e| format!("{}: {e}", tmp.display()))?;
    std::fs::rename(&tmp, &path).map_err(|e| format!("{}: {e}", path.display()))
}

/// The medium's device: the one the initramfs found ([`DEVICE_RECORD`]),
/// else from the kernel command line, as archiso's own mount handler finds
/// it: `archisodevice`, else `archisosearchuuid` (`/dev/disk/by-uuid`), else
/// `archisolabel` (`/dev/disk/by-label`). The link is resolved, so this is
/// the block device itself (`/dev/sda`, `/dev/sr0`). For an ISO kept as a
/// file this may attach that file again, read-only ([`locate`]).
pub fn device<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    locate(m).ok()
}

/// [`device`], saying why there is none.
///
/// # Errors
///
/// No medium on the command line, a recorded device that is gone, or an
/// ISO file that cannot be attached again or is not this boot's ISO.
pub fn locate<E: Exec>(m: &Machine<E>) -> Result<PathBuf, String> {
    if let Ok(text) = std::fs::read_to_string(m.path(DEVICE_RECORD)) {
        // The record is the initramfs' word for this boot: a device that
        // is gone is no medium, never a guess from the command line.
        let record = Record::parse(&text)?;
        if let Some(file) = record.file {
            return iso_file(m, record.dev, file);
        }
        if record.dev.starts_with("/dev/") && m.path(record.dev).exists() {
            return Ok(PathBuf::from(record.dev));
        }
        // A name the initramfs made that the live system's /dev does not
        // keep (Ventoy's /dev/mapper/ventoy is made by its own dmsetup,
        // not by udev): the same device by its number, which the kernel
        // keeps for the whole boot.
        return record
            .number
            .and_then(|n| by_number(m, n))
            .ok_or_else(|| format!("the medium the initramfs found, {}, is gone", record.dev));
    }
    from_cmdline(m)
        .ok_or_else(|| "the kernel command line names no install medium that is present".into())
}

/// [`DEVICE_RECORD`], read.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
struct Record<'a> {
    dev: &'a str,
    number: Option<&'a str>,
    /// The ISO file under [`HOST_MOUNT`], when the medium is one.
    file: Option<&'a str>,
}

impl<'a> Record<'a> {
    /// Two lines, or three (ADR 0175): a record from an older initramfs
    /// reads as it always did. A file that is not a plain path inside
    /// [`HOST_MOUNT`] makes the whole record no record.
    fn parse(text: &'a str) -> Result<Self, String> {
        let mut lines = text.lines();
        let mut field = || lines.next().map(str::trim).filter(|l| !l.is_empty());
        let (dev, number) = (field().unwrap_or(""), field());
        // The file's name as the stick has it, never trimmed.
        let file = lines.next().filter(|l| !l.is_empty());
        if let Some(bad) = file.filter(|f| !path_ok(f)) {
            return Err(format!(
                "{DEVICE_RECORD} names no file inside {HOST_MOUNT}: {bad:?}"
            ));
        }
        Ok(Self { dev, number, file })
    }
}

/// The ISO kept as the file `file` under [`HOST_MOUNT`], as a read-only
/// loop device proved to be this boot's ISO (ADR 0175): the loop the
/// initramfs attached (`recorded`) while it still holds the file, else one
/// attached since, else the file attached again. archiso lets the medium
/// go after `copytoram` with `umount -d`, which detaches that loop; its
/// node stays, empty, or is reused for another file.
fn iso_file<E: Exec>(m: &Machine<E>, recorded: &str, file: &str) -> Result<PathBuf, String> {
    let path = format!("{HOST_MOUNT}/{file}");
    let held = loop_name(recorded)
        .filter(|n| holds(m, n, &path))
        .map(str::to_owned)
        .or_else(|| holding(m, &path));
    if let Some(name) = held {
        let dev = format!("/dev/{name}");
        this_iso(m, &dev)?;
        return Ok(PathBuf::from(dev));
    }
    let out = m
        .exec
        .output("losetup", &["-r", "-f", "--show", &path])
        .map_err(|e| format!("cannot attach the ISO file {path} again: {e}"))?;
    let dev = out.lines().next().unwrap_or("").trim();
    let Some(name) = loop_name(dev).filter(|n| holds(m, n, &path)) else {
        return Err(format!(
            "losetup attached {path} as {dev:?}, which is not a read-only loop device holding it"
        ));
    };
    let dev = format!("/dev/{name}");
    if let Err(e) = this_iso(m, &dev) {
        // Ours, and not the medium: let it go again.
        let _ = m.exec.output("losetup", &["-d", &dev]);
        return Err(e);
    }
    Ok(PathBuf::from(dev))
}

/// `loopN` of `/dev/loopN`.
fn loop_name(dev: &str) -> Option<&str> {
    let name = dev.strip_prefix("/dev/")?;
    let n = name.strip_prefix("loop")?;
    (!n.is_empty() && n.bytes().all(|b| b.is_ascii_digit())).then_some(name)
}

/// Whether loop device `name` is attached read-only to `path`, as the
/// kernel says (`/sys/block/<name>/loop/backing_file`, `ro`).
fn holds<E: Exec>(m: &Machine<E>, name: &str, path: &str) -> bool {
    let read = |f: &str| std::fs::read_to_string(m.path(&format!("/sys/block/{name}/{f}")));
    read("loop/backing_file").is_ok_and(|b| b.trim_end_matches('\n') == path)
        && read("ro").is_ok_and(|r| r.trim() == "1")
}

/// The first loop device, by number, attached read-only to `path`.
fn holding<E: Exec>(m: &Machine<E>, path: &str) -> Option<String> {
    let mut loops: Vec<(u32, String)> = std::fs::read_dir(m.path("/sys/block"))
        .ok()?
        .filter_map(|e| {
            let name = e.ok()?.file_name().into_string().ok()?;
            let n = name.strip_prefix("loop")?.parse().ok()?;
            Some((n, name))
        })
        .collect();
    loops.sort_unstable();
    loops
        .into_iter()
        .map(|(_, name)| name)
        .find(|name| holds(m, name, path))
}

/// That `dev` is this boot's ISO: its ISO 9660 UUID (what blkid reads, as
/// the initramfs read it on the file) is `archisosearchuuid`.
fn this_iso<E: Exec>(m: &Machine<E>, dev: &str) -> Result<(), String> {
    let cmdline = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    let want = cmdline
        .split_whitespace()
        .find_map(|w| w.strip_prefix("archisosearchuuid="))
        .filter(|u| !u.is_empty())
        .ok_or("the kernel command line has no archisosearchuuid to prove the ISO file by")?;
    let got = m
        .exec
        .output("blkid", &["-p", "-o", "value", "-s", "UUID", dev])
        .map_err(|e| format!("cannot read the ISO 9660 UUID of {dev}: {e}"))?;
    let got = got.trim();
    if got == want {
        Ok(())
    } else {
        Err(format!(
            "{dev} holds the ISO with UUID {got:?}, not this boot's {want}"
        ))
    }
}

/// The medium as the kernel command line names it.
fn from_cmdline<E: Exec>(m: &Machine<E>) -> Option<PathBuf> {
    let cmdline = std::fs::read_to_string(m.path("/proc/cmdline")).ok()?;
    let arg = |k: &str| {
        cmdline
            .split_whitespace()
            .find_map(|w| w.strip_prefix(k)?.strip_prefix('='))
            .filter(|v| !v.is_empty())
    };
    let link = if let Some(d) = arg("archisodevice") {
        resolve_spec(d)?
    } else if let Some(u) = arg("archisosearchuuid") {
        by("uuid", u)?
    } else {
        by("label", arg("archisolabel")?)?
    };
    let target = std::fs::canonicalize(m.path(&link)).ok()?;
    // Back to a path on the machine (tests run under a root directory).
    let root = std::fs::canonicalize(&m.root).ok()?;
    let on_machine = target.strip_prefix(&root).ok()?;
    Some(Path::new("/").join(on_machine))
}

/// The block device numbered `major:minor` (`/sys/dev/block`), as `/dev`
/// names it now.
fn by_number<E: Exec>(m: &Machine<E>, number: &str) -> Option<PathBuf> {
    let (major, minor) = number.split_once(':')?;
    if [major, minor]
        .iter()
        .any(|p| p.is_empty() || !p.bytes().all(|b| b.is_ascii_digit()))
    {
        return None;
    }
    let uevent =
        std::fs::read_to_string(m.path(&format!("/sys/dev/block/{number}/uevent"))).ok()?;
    let name = uevent.lines().find_map(|l| l.strip_prefix("DEVNAME="))?;
    let dev = format!("/dev/{name}");
    (!name.contains("..") && m.path(&dev).exists()).then(|| PathBuf::from(dev))
}

/// `UUID=x`, `LABEL=x` or a device path, as archiso's `resolve_device`
/// reads them.
fn resolve_spec(spec: &str) -> Option<String> {
    if let Some(u) = spec.strip_prefix("UUID=") {
        by("uuid", u)
    } else if let Some(l) = spec.strip_prefix("LABEL=") {
        by("label", l)
    } else {
        spec.starts_with("/dev/").then(|| spec.to_owned())
    }
}

/// A `/dev/disk/by-*` link; a name that would leave that directory is no
/// name.
fn by(kind: &str, name: &str) -> Option<String> {
    (!name.is_empty() && !name.contains('/') && name != "." && name != "..")
        .then(|| format!("/dev/disk/by-{kind}/{name}"))
}

/// The medium, mounted for the check: archiso's mount when it is there,
/// else our own read-only one, unmounted on drop.
pub(crate) struct Mounted<'a, E: Exec> {
    m: &'a Machine<E>,
    root: PathBuf,
    own: bool,
}

impl<E: Exec> Mounted<'_, E> {
    /// Where the medium's files are.
    pub(crate) fn root(&self) -> &Path {
        &self.root
    }
}

impl<E: Exec> Drop for Mounted<'_, E> {
    /// Unmounts our own mount and leaves [`OWN_MOUNT`] in place. The
    /// medium check (its own mount namespace, `PrivateMounts=yes`) and the
    /// installer (the live system's) each mount the medium there, on the
    /// one `/run` both share. A directory removed in one namespace takes
    /// every other namespace's mount on it away (the kernel's rmdir
    /// detaches them, lazily): the installer asking whether the medium
    /// carries the image took the medium from a check reading it, whose
    /// next file then could not be opened (seen from a Ventoy stick,
    /// 2026-12-22).
    fn drop(&mut self) {
        if self.own {
            let _ = self.m.exec.output("umount", &[OWN_MOUNT]);
        }
    }
}

pub(crate) fn mount<E: Exec>(m: &Machine<E>) -> Result<Mounted<'_, E>, String> {
    let at = m.path(BOOTMNT);
    if at.join(MANIFEST).is_file() {
        return Ok(Mounted {
            m,
            root: at,
            own: false,
        });
    }
    let dev = locate(m)?;
    let dev = dev.to_string_lossy();
    std::fs::create_dir_all(m.path(OWN_MOUNT)).map_err(|e| format!("{OWN_MOUNT}: {e}"))?;
    m.exec
        // No -t: Rufus' ISO mode leaves a FAT copy of the files, not ISO 9660.
        .output("mount", &["-o", "ro", &dev, OWN_MOUNT])
        .map_err(|e| format!("cannot mount {dev}: {e}"))?;
    Ok(Mounted {
        m,
        root: m.path(OWN_MOUNT),
        own: true,
    })
}

/// Check the medium; `progress` gets each [`Verdict::Checking`] step
/// (about every 64 MiB) and the final verdict is returned.
pub fn check<E: Exec>(m: &Machine<E>, progress: &mut dyn FnMut(&Verdict)) -> Verdict {
    let cmdline = std::fs::read_to_string(m.path("/proc/cmdline")).unwrap_or_default();
    if cmdline.split_whitespace().any(|w| w == OFF) {
        return Verdict::Off;
    }
    let medium = match mount(m) {
        Ok(x) => x,
        Err(detail) => return Verdict::Unavailable { detail },
    };
    check_at(m, &medium.root, &m.path(KEYRING), progress)
}

/// [`check`] against a medium already at `root`, its manifest signed by
/// the key in `keyring` (also what `iso/build.sh` runs on the ISO it
/// built, read back).
pub fn check_at<E: Exec>(
    m: &Machine<E>,
    root: &Path,
    keyring: &Path,
    progress: &mut dyn FnMut(&Verdict),
) -> Verdict {
    let (manifest, sig) = (root.join(MANIFEST), root.join(SIGNATURE));
    let text = match std::fs::read_to_string(&manifest) {
        Ok(t) => t,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => {
            return Verdict::Unavailable {
                detail: format!("the medium has no {MANIFEST} (not a Simurvan ISO?)"),
            };
        }
        Err(e) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail: format!("cannot be read ({e})"),
            };
        }
    };
    let signed = match verify_signature(m, keyring, &manifest, &sig) {
        Ok(k) => k,
        Err(detail) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail,
            };
        }
    };
    let list = match Manifest::parse(m.arch, &text) {
        Ok(l) => l,
        Err(detail) => {
            return Verdict::Bad {
                file: MANIFEST.into(),
                detail,
            };
        }
    };
    let ram = m.path(RAM_COPY);
    let files: Vec<(PathBuf, &Entry)> = list
        .entries
        .iter()
        .map(|e| (source(m.arch, root, &ram, &e.path), e))
        .collect();
    let mut total = 0u64;
    for (p, e) in &files {
        match std::fs::metadata(p) {
            Ok(md) if md.is_file() => total += md.len(),
            Ok(_) => return bad(e, "is not a file"),
            Err(_) => return bad(e, "is missing"),
        }
    }
    let mut done = 0u64;
    let mut reported = 0u64;
    progress(&Verdict::Checking { done, total });
    let mut buf = vec![0u8; BUF];
    for (p, e) in &files {
        let sum = digest(p, &e.path, Table::Prove, &mut buf, &mut |n| {
            done += n;
            if done - reported >= 64 << 20 {
                reported = done;
                progress(&Verdict::Checking { done, total });
            }
        });
        match sum {
            Ok(sum) if sum == e.sha256 => {}
            Ok(_) => return bad(e, "is not as built (its SHA-256 differs)"),
            Err(detail) => return bad(e, &detail),
        }
    }
    Verdict::Good {
        key: signed.key,
        signer: signed.signer,
        files: files.len(),
    }
}

fn bad(e: &Entry, detail: &str) -> Verdict {
    Verdict::Bad {
        file: e.path.clone(),
        detail: detail.into(),
    }
}

/// Where a manifest entry is read from: the root image from archiso's copy
/// in RAM when there is one (what the live system runs on), every other
/// file from the medium.
pub(crate) fn source(arch: Arch, root: &Path, ram: &Path, rel: &str) -> PathBuf {
    if rel == root_image(arch) {
        let copy = ram.join("airootfs.sfs");
        if copy.is_file() {
            return copy;
        }
    }
    root.join(rel)
}

/// A good signature, as gpgv's status lines say it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Signed {
    /// The primary fingerprint of the key that signed (`VALIDSIG`'s last
    /// field; the signing key's own when an older gpgv leaves it out).
    pub(crate) key: String,
    pub(crate) signer: Signer,
}

/// `gpgv` against [`KEYRING`] alone: the key that made a valid signature,
/// or why there is none.
pub(crate) fn verify_signature<E: Exec>(
    m: &Machine<E>,
    keyring: &Path,
    data: &Path,
    sig: &Path,
) -> Result<Signed, String> {
    if !keyring.is_file() {
        return Err(format!(
            "cannot be checked: no key at {}",
            keyring.display()
        ));
    }
    if !sig.is_file() {
        return Err(format!("has no signature ({SIGNATURE} is missing)"));
    }
    let out = m
        .exec
        .output(
            "gpgv",
            &[
                "--status-fd",
                "1",
                "--keyring",
                &keyring.to_string_lossy(),
                &sig.to_string_lossy(),
                &data.to_string_lossy(),
            ],
        )
        .map_err(|_| {
            "is not signed by the key this medium carries (gpgv refused its signature)".to_owned()
        })?;
    signed(&out)
}

/// What gpgv's machine-readable status (`--status-fd`) says of a detached
/// signature that it took (exit 0), decided on its words alone, never on
/// its human text:
/// * exactly one signature, `GOODSIG` and one `VALIDSIG`; gpgv exits 0 for
///   a signature by an expired or revoked key too (`EXPKEYSIG`,
///   `REVKEYSIG`, with a `VALIDSIG`), and for an expired signature
///   (`EXPSIG`): each is refused, as pacman refuses them;
/// * `VALIDSIG <signing key> … <primary key>`: both whole fingerprints
///   (40 hexadecimal digits, or 64 for a v5 key), the primary naming the
///   key ([`Signer::of`]). gpgv names a subkey's primary only through the
///   binding signature it checked, so a subkey of another key put under
///   the release key's primary is no key at all (it says `NO_PUBKEY`).
fn signed(status: &str) -> Result<Signed, String> {
    let words: Vec<Vec<&str>> = status
        .lines()
        .filter_map(|l| l.strip_prefix("[GNUPG:] "))
        .map(|l| l.split_whitespace().collect())
        .collect();
    let count = |w: &str| words.iter().filter(|f| f.first() == Some(&w)).count();
    let refused = [
        ("BADSIG", "has a bad signature"),
        ("ERRSIG", "has a signature gpgv cannot check"),
        ("REVKEYSIG", "is signed by a key that is revoked"),
        ("EXPKEYSIG", "is signed by a key that has expired"),
        ("EXPSIG", "has a signature that has expired"),
    ];
    if let Some((_, why)) = refused.iter().find(|(w, _)| count(w) > 0) {
        return Err(format!("{why} (download a current ISO)"));
    }
    if count("NEWSIG") > 1 || count("GOODSIG") > 1 || count("VALIDSIG") > 1 {
        return Err("carries more than one signature (Simurvan signs it once)".into());
    }
    if count("GOODSIG") != 1 {
        return Err("is not signed by the key this medium carries (no good signature)".into());
    }
    let fields = words
        .iter()
        .find(|f| f.first() == Some(&"VALIDSIG"))
        .ok_or("is not signed by the key this medium carries (no valid signature)")?;
    let fpr = |s: &str| {
        (matches!(s.len(), 40 | 64) && s.bytes().all(|b| b.is_ascii_hexdigit()))
            .then(|| s.to_ascii_uppercase())
    };
    let bad_fpr = || "has a signature whose key gpgv does not name by its fingerprint".to_owned();
    let signing = fields.get(1).and_then(|s| fpr(s)).ok_or_else(bad_fpr)?;
    // An older gpgv leaves the primary out: then the signing key is the
    // key, which is the release key only if it is its primary itself.
    let key = match fields.get(10) {
        Some(p) => fpr(p).ok_or_else(bad_fpr)?,
        None => signing,
    };
    Ok(Signed {
        signer: Signer::of(&key),
        key,
    })
}

/// What [`digest`] does with a boot image's boot information table.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Table {
    /// Zero it: the tree before the ISO is made, where the table holds
    /// whatever the boot loader's own build left there.
    Zero,
    /// Prove it as xorriso writes it ([`boot_info_table`]), then zero it:
    /// the medium.
    Prove,
}

/// The SHA-256 the manifest carries for the file `rel` at `p`, telling
/// `read` how many bytes it read as it goes; a boot image with a boot
/// information table is hashed with the table zeroed ([`Table`]).
fn digest(
    p: &Path,
    rel: &str,
    table: Table,
    buf: &mut [u8],
    read: &mut dyn FnMut(u64),
) -> Result<[u8; 32], String> {
    let mut f = std::fs::File::open(p).map_err(|e| format!("cannot be read ({e})"))?;
    let mut h = Sha256::new();
    if BOOT_INFO_TABLE_FILES.contains(&rel) {
        let mut data = Vec::new();
        (&mut f)
            .take(BOOT_IMAGE_MAX + 1)
            .read_to_end(&mut data)
            .map_err(|e| format!("cannot be read ({e})"))?;
        if data.len() as u64 > BOOT_IMAGE_MAX {
            return Err("is too big for a boot image".into());
        }
        read(data.len() as u64);
        if table == Table::Prove {
            boot_info_table(&data)?;
        }
        data.get_mut(BOOT_INFO_TABLE)
            .ok_or("is too short for a boot image")?
            .fill(0);
        h.update(&data);
        return Ok(h.finalize().into());
    }
    loop {
        match f.read(buf) {
            Ok(0) => break,
            Ok(n) => {
                h.update(&buf[..n]);
                read(n as u64);
            }
            Err(e) if e.kind() == std::io::ErrorKind::Interrupted => {}
            Err(e) => return Err(format!("cannot be read ({e})")),
        }
    }
    Ok(h.finalize().into())
}

/// The El Torito boot information table in `image`, as xorriso writes it
/// on the ISO: the primary volume descriptor's sector (16), the image's
/// own sector, its length in bytes, the sum of its 32-bit little-endian
/// words from byte 64 on (the last one zero-padded), then 40 zero bytes.
fn boot_info_table(image: &[u8]) -> Result<(), String> {
    let t = image
        .get(BOOT_INFO_TABLE)
        .ok_or("is too short for a boot image")?;
    let word = |i: usize| u32::from_le_bytes([t[i], t[i + 1], t[i + 2], t[i + 3]]);
    let sum = image[BOOT_INFO_TABLE.end..].chunks(4).fold(0u32, |s, c| {
        let mut w = [0u8; 4];
        w[..c.len()].copy_from_slice(c);
        s.wrapping_add(u32::from_le_bytes(w))
    });
    let fault = if word(0) != 16 {
        "names no primary volume descriptor at sector 16"
    } else if word(4) < 17 {
        "names a sector for itself inside the ISO's system area"
    } else if u64::from(word(8)) != image.len() as u64 {
        "names a length other than its own"
    } else if word(12) != sum {
        "has a checksum its bytes do not add up to"
    } else if t[24..].iter().any(|&b| b != 0) {
        "has bytes where it must have zeros"
    } else {
        return Ok(());
    };
    Err(format!(
        "is not as built: its boot information table {fault}"
    ))
}

/// The manifest of the tree at `root`: every regular file but the manifest
/// and its signature, sorted, in [`Manifest::parse`]'s format.
///
/// # Errors
///
/// Fails on a file that cannot be read, a symlink or special file (an ISO
/// 9660 tree has none), or a name the manifest cannot carry.
pub fn write_manifest(arch: Arch, root: &Path) -> Result<String, String> {
    let mut paths = Vec::new();
    walk(root, root, &mut paths)?;
    paths.sort();
    let mut out = String::new();
    let mut buf = vec![0u8; BUF];
    for rel in paths {
        if rel == MANIFEST || rel == SIGNATURE {
            continue;
        }
        if !path_ok(&rel) {
            return Err(format!("{rel}: a name the manifest cannot carry"));
        }
        let p = root.join(&rel);
        let sum = digest(&p, &rel, Table::Zero, &mut buf, &mut |_| {})
            .map_err(|e| format!("{}: {e}", p.display()))?;
        out.push_str(&hex(&sum));
        out.push_str("  ");
        out.push_str(&rel);
        out.push('\n');
    }
    Manifest::parse(arch, &out)?;
    Ok(out)
}

fn walk(root: &Path, dir: &Path, out: &mut Vec<String>) -> Result<(), String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for ent in rd {
        let ent = ent.map_err(|e| format!("{}: {e}", dir.display()))?;
        let p = ent.path();
        let ty = ent
            .file_type()
            .map_err(|e| format!("{}: {e}", p.display()))?;
        if ty.is_dir() {
            walk(root, &p, out)?;
        } else if ty.is_file() {
            let rel = p
                .strip_prefix(root)
                .map_err(|e| e.to_string())?
                .to_str()
                .ok_or_else(|| format!("{}: not UTF-8", p.display()))?
                .to_owned();
            out.push(rel);
        } else {
            return Err(format!("{}: not a file or a directory", p.display()));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;

    /// The `x86_64` ISO's live root image: what every fixture medium here is.
    const ROOT_IMAGE: &str = "arch/x86_64/airootfs.sfs";

    const FPR: &str = "0123456789ABCDEF0123456789ABCDEF01234567";

    fn write(root: &Path, rel: &str, data: &[u8]) {
        let p = root.join(rel.trim_start_matches('/'));
        if let Some(d) = p.parent() {
            std::fs::create_dir_all(d).ok();
        }
        std::fs::write(p, data).ok();
    }

    /// A machine whose medium is mounted at archiso's place, with a
    /// manifest of its files and a key; `gpgv` answers from `script`.
    fn machine(script: Script) -> Option<(tempfile::TempDir, Machine<Script>)> {
        let t = tempfile::tempdir().ok()?;
        let r = t.path();
        let med = r.join(BOOTMNT.trim_start_matches('/'));
        write(&med, ROOT_IMAGE, &vec![7u8; 3 * BUF + 5]);
        write(&med, "arch/boot/x86_64/vmlinuz-linux", b"kernel");
        write(&med, "EFI/BOOT/BOOTx64.EFI", b"loader");
        let man = write_manifest(Arch::X86_64, &med).ok()?;
        write(&med, MANIFEST, man.as_bytes());
        write(&med, SIGNATURE, b"sig");
        write(r, KEYRING, b"key");
        write(
            r,
            "proc/cmdline",
            b"archisobasedir=arch archisosearchuuid=2026-11-30-00-00-00-00 quiet\n",
        );
        let m = Machine {
            root: r.to_path_buf(),
            exec: script,
            arch: simurvan_system::Arch::X86_64,
        };
        Some((t, m))
    }

    fn good_sig() -> Script {
        Script::default().ok(
            "gpgv --status-fd 1 --keyring",
            &format!("[GNUPG:] NEWSIG\n[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {FPR} 2026-11-30 0 4 0 1 10 00 {FPR}\n"),
        )
    }

    fn run(m: &Machine<Script>) -> (Verdict, Vec<Verdict>) {
        let mut seen = Vec::new();
        let v = check(m, &mut |p| seen.push(p.clone()));
        (v, seen)
    }

    #[test]
    fn a_medium_as_built_is_good() {
        let (_t, m) = machine(good_sig()).expect("test fixture");
        let (v, steps) = run(&m);
        assert_eq!(
            v,
            Verdict::Good {
                key: FPR.into(),
                signer: Signer::Other,
                files: 3
            }
        );
        assert!(v.allows_install());
        assert!(!v.is_release(), "a test key is not the release key");
        assert_eq!(
            steps.first(),
            Some(&Verdict::Checking {
                done: 0,
                total: 3 * BUF as u64 + 5 + 6 + 6
            })
        );
        let med = m.path(BOOTMNT);
        assert_eq!(
            m.exec.seen(),
            vec![format!(
                "gpgv --status-fd 1 --keyring {} {} {}",
                m.path(KEYRING).display(),
                med.join(SIGNATURE).display(),
                med.join(MANIFEST).display()
            )]
        );
    }

    #[test]
    fn one_changed_byte_is_bad_and_names_the_file() {
        let (_t, m) = machine(good_sig()).expect("test fixture");
        let p = m.path(BOOTMNT).join(ROOT_IMAGE);
        let mut data = std::fs::read(&p).unwrap_or_default();
        if let Some(b) = data.get_mut(2 * BUF + 1) {
            *b ^= 1;
        }
        std::fs::write(&p, data).ok();
        let (v, _) = run(&m);
        assert_eq!(
            v,
            Verdict::Bad {
                file: ROOT_IMAGE.into(),
                detail: "is not as built (its SHA-256 differs)".into()
            }
        );
        assert!(!v.allows_install());
        assert!(v.summary().contains("Write the ISO to the stick again"));
    }

    #[test]
    fn a_missing_file_is_bad_before_anything_is_read() {
        let (_t, m) = machine(good_sig()).expect("test fixture");
        std::fs::remove_file(m.path(BOOTMNT).join("EFI/BOOT/BOOTx64.EFI")).ok();
        let (v, steps) = run(&m);
        assert_eq!(
            v,
            Verdict::Bad {
                file: "EFI/BOOT/BOOTx64.EFI".into(),
                detail: "is missing".into()
            }
        );
        assert!(steps.is_empty(), "{steps:?}");
    }

    #[test]
    fn a_signature_gpgv_refuses_is_bad_and_nothing_is_hashed() {
        let s = Script::default().fail("gpgv", "BAD signature");
        let (_t, m) = machine(s).expect("test fixture");
        let (v, steps) = run(&m);
        assert!(
            matches!(&v, Verdict::Bad { file, .. } if file == MANIFEST),
            "{v:?}"
        );
        assert!(steps.is_empty(), "{steps:?}");
    }

    #[test]
    fn a_subkeys_signature_names_the_primary_key() {
        let sub = "FEDCBA9876543210FEDCBA9876543210FEDCBA98";
        let s = Script::default().ok(
            "gpgv",
            &format!(
                "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {sub} 2026-11-30 1 0 4 0 22 10 00 {FPR}\n"
            ),
        );
        let (_t, m) = machine(s).expect("test fixture");
        assert!(matches!(run(&m).0, Verdict::Good { key, .. } if key == FPR));
    }

    #[test]
    fn gpgv_without_a_valid_signature_line_is_bad() {
        let s = Script::default().ok("gpgv", "[GNUPG:] NEWSIG\n[GNUPG:] ERRSIG X\n");
        let (_t, m) = machine(s).expect("test fixture");
        assert!(matches!(run(&m).0, Verdict::Bad { .. }));
    }

    #[test]
    fn no_signature_or_no_key_is_bad_without_running_gpgv() {
        let (_t, m) = machine(Script::default()).expect("test fixture");
        std::fs::remove_file(m.path(BOOTMNT).join(SIGNATURE)).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
        let (_t, m) = machine(Script::default()).expect("test fixture");
        std::fs::remove_file(m.path(KEYRING)).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn a_tampered_manifest_line_is_refused() {
        let (_t, m) = machine(good_sig()).expect("test fixture");
        let p = m.path(BOOTMNT).join(MANIFEST);
        let t = std::fs::read_to_string(&p).unwrap_or_default();
        std::fs::write(&p, t.replace("EFI/BOOT", "../BOOT")).ok();
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == MANIFEST));
    }

    #[test]
    fn the_root_image_is_checked_as_the_copy_in_ram() {
        // archiso copied the image to RAM and unmounted the medium; the
        // check mounts it again, read-only, from the command line's UUID.
        let (_t, m) = remounted().expect("test fixture");
        write(
            &m.root,
            &format!("{RAM_COPY}/airootfs.sfs"),
            &vec![7u8; 3 * BUF + 5],
        );
        std::fs::remove_file(m.path(OWN_MOUNT).join(ROOT_IMAGE)).ok();
        let s = Script::default()
            .ok(MOUNT, "")
            .ok(
                "gpgv --status-fd 1 --keyring",
                &format!("[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {FPR} x\n"),
            )
            .ok(UMOUNT, "");
        let m = scripted(&m, s);
        let (v, _) = run(&m);
        assert!(matches!(v, Verdict::Good { files: 3, .. }), "{v:?}");
        assert!(
            m.exec
                .seen()
                .last()
                .is_some_and(|c| c.starts_with("umount")),
            "{:?}",
            m.exec.seen()
        );
        // The copy in RAM is what counts: damage there is found.
        write(&m.root, &format!("{RAM_COPY}/airootfs.sfs"), b"short");
        let s = Script::default()
            .ok("mount", "")
            .ok(
                "gpgv",
                &format!("[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {FPR} x\n"),
            )
            .ok("umount", "");
        let m = scripted(&m, s);
        assert!(matches!(run(&m).0, Verdict::Bad { file, .. } if file == ROOT_IMAGE));
    }

    #[test]
    fn no_medium_found_is_unavailable_and_blocks_the_install() {
        let (_t, m) = machine(Script::default()).expect("test fixture");
        std::fs::remove_dir_all(m.path(BOOTMNT)).ok();
        let (v, _) = run(&m);
        assert!(matches!(v, Verdict::Unavailable { .. }), "{v:?}");
        assert!(!v.allows_install());
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    #[test]
    fn off_on_the_command_line_skips_the_check() {
        let (_t, m) = machine(Script::default()).expect("test fixture");
        write(
            &m.root,
            "proc/cmdline",
            b"archisobasedir=arch simurvan.medium_check=off\n",
        );
        let (v, _) = run(&m);
        assert_eq!(v, Verdict::Off);
        assert!(v.allows_install());
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    /// A medium copytoram let go, found again by its device
    /// (archisosearchuuid's `/dev/sdb`): its files at [`OWN_MOUNT`], as if
    /// mounted there.
    fn remounted() -> Option<(tempfile::TempDir, Machine<Script>)> {
        let (t, m) = machine(Script::default())?;
        let own = m.path(OWN_MOUNT);
        std::fs::create_dir_all(own.parent()?).ok()?;
        std::fs::rename(m.path(BOOTMNT), &own).ok()?;
        write(&m.root, "dev/sdb", b"");
        std::fs::create_dir_all(m.path("/dev/disk/by-uuid")).ok()?;
        std::os::unix::fs::symlink(
            "../../sdb",
            m.path("/dev/disk/by-uuid/2026-11-30-00-00-00-00"),
        )
        .ok()?;
        Some((t, m))
    }

    /// The same machine, its programs answering as `exec` says.
    fn scripted(m: &Machine<Script>, exec: Script) -> Machine<Script> {
        Machine {
            root: m.root.clone(),
            exec,
            arch: simurvan_system::Arch::X86_64,
        }
    }

    const MOUNT: &str = "mount -o ro /dev/sdb /run/simurvan/medium-mnt";
    const UMOUNT: &str = "umount /run/simurvan/medium-mnt";

    #[test]
    fn our_own_mount_leaves_its_mountpoint_in_place() {
        // The check (its own mount namespace) and the installer (the
        // live system's) both mount the medium at OWN_MOUNT, a directory
        // of /run that both namespaces share. Removing it from one
        // namespace lazily detaches every other namespace's mount on it.
        let (t, m) = remounted().expect("test fixture");
        let own = m.path(OWN_MOUNT);
        let (from, to) = (own.clone(), t.path().join("unmounted"));
        // After our umount, what is left at OWN_MOUNT is an empty directory.
        let s = Script::default()
            .ok(MOUNT, "")
            .ok(UMOUNT, "")
            .effect(UMOUNT, move || {
                std::fs::rename(&from, &to).ok();
                std::fs::create_dir(&from).ok();
            });
        let m = scripted(&m, s);
        let md = mount(&m).expect("mounted");
        assert!(md.own);
        drop(md);
        assert_eq!(m.exec.seen(), [MOUNT, UMOUNT]);
        assert!(
            own.is_dir(),
            "{OWN_MOUNT} was removed: the check standing on it in its own namespace loses its medium"
        );
    }

    #[test]
    fn the_installer_looking_at_the_medium_mid_check_leaves_the_check_its_medium() {
        // Seen from a Ventoy stick, 2026-12-22: copytoram let the medium
        // go, the check mounted it again in its namespace, and the
        // installer, in the live system's, asked whether the medium
        // carries the image while the check read. Stand-in for the
        // kernel: after the installer's umount its view of OWN_MOUNT is
        // empty (the check's files are under a mount it does not see); a
        // directory then removed takes the check's mount with it (rmdir's
        // detach_mounts), one still there keeps it.
        let (t, m) = remounted().expect("test fixture");
        let own = m.path(OWN_MOUNT);
        let check_ns = t.path().join("check-namespace");
        let installer = std::rc::Rc::new(std::cell::Cell::new(false));
        let (flag, from, to) = (installer.clone(), own.clone(), check_ns.clone());
        let s = Script::default()
            .ok(MOUNT, "")
            .ok(
                "gpgv --status-fd 1 --keyring",
                &format!("[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG {FPR} x\n"),
            )
            .ok(MOUNT, "")
            .ok(UMOUNT, "")
            .ok(UMOUNT, "")
            .effect(UMOUNT, move || {
                if flag.get() {
                    std::fs::rename(&from, &to).ok();
                    std::fs::create_dir(&from).ok();
                }
            });
        let m = scripted(&m, s);
        let mut asked = false;
        let v = check(&m, &mut |_| {
            if std::mem::replace(&mut asked, true) {
                return;
            }
            installer.set(true);
            let _ = crate::image::on_medium(&m);
            installer.set(false);
            // Back in the check's namespace, if its mount is still there.
            if own.is_dir() {
                std::fs::remove_dir(&own).ok();
                std::fs::rename(&check_ns, &own).ok();
            }
        });
        assert!(asked);
        assert!(matches!(v, Verdict::Good { files: 3, .. }), "{v:?}");
    }

    #[test]
    fn device_follows_archisos_parameters() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        write(r, "dev/sr0", b"");
        write(r, "dev/sda", b"");
        std::fs::create_dir_all(r.join("dev/disk/by-uuid")).ok();
        std::fs::create_dir_all(r.join("dev/disk/by-label")).ok();
        std::os::unix::fs::symlink("../../sr0", r.join("dev/disk/by-uuid/U1")).ok();
        std::os::unix::fs::symlink("../../sda", r.join("dev/disk/by-label/SIMURVAN_202611")).ok();
        for (cmd, want) in [
            (
                "archisosearchuuid=U1 archisolabel=SIMURVAN_202611",
                Some("/dev/sr0"),
            ),
            ("archisolabel=SIMURVAN_202611", Some("/dev/sda")),
            ("archisodevice=UUID=U1", Some("/dev/sr0")),
            ("archisodevice=/dev/sda", Some("/dev/sda")),
            ("archisosearchuuid=../../sda", None),
            ("archisosearchuuid=gone", None),
            ("quiet", None),
        ] {
            write(r, "proc/cmdline", cmd.as_bytes());
            assert_eq!(device(&m), want.map(PathBuf::from), "{cmd}");
        }
    }

    /// The medium as the initramfs found it, which the command line
    /// cannot name: Ventoy's mapper (it never gets a by-uuid link) or the
    /// loop device of an ISO kept as a file. After copytoram the live
    /// system finds it there, not as no medium at all (which made the
    /// offline install go looking for download servers).
    #[test]
    fn the_medium_the_initramfs_found_is_found_again() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        write(r, "dev/mapper/ventoy", b"");
        write(r, "dev/loop0", b"");
        write(
            r,
            "proc/cmdline",
            b"archisobasedir=arch archisosearchuuid=2026-12-08-00-00-00-00 quiet\n",
        );
        assert_eq!(device(&m), None, "no by-uuid link, no record");
        for dev in ["/dev/mapper/ventoy", "/dev/loop0"] {
            write(r, &DEVICE_RECORD[1..], format!("{dev}\n").as_bytes());
            assert_eq!(device(&m), Some(PathBuf::from(dev)));
        }
        // A record naming what is not a device here is no medium.
        write(r, &DEVICE_RECORD[1..], b"/dev/gone\n");
        assert_eq!(device(&m), None);
    }

    /// Ventoy maps the ISO file inside its exFAT (or NTFS) partition to
    /// `/dev/mapper/ventoy` with its own dmsetup in the initramfs; the live
    /// system's udev may not make that name again after copytoram. The
    /// record's device number finds the same mapper as `/dev/dm-0`.
    #[test]
    fn ventoys_mapper_is_found_again_by_its_number_after_copytoram() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().ok("mount -o ro /dev/dm-0 /run/simurvan/medium-mnt", ""),
            arch: simurvan_system::Arch::X86_64,
        };
        write(r, "dev/dm-0", b"");
        write(
            r,
            "sys/dev/block/253:0/uevent",
            b"MAJOR=253\nMINOR=0\nDEVNAME=dm-0\nDEVTYPE=disk\n",
        );
        write(r, "run/archiso/copytoram/airootfs.sfs", b"");
        write(r, &DEVICE_RECORD[1..], b"/dev/mapper/ventoy\n253:0\n");
        assert_eq!(device(&m), Some(PathBuf::from("/dev/dm-0")));
        assert!(mount(&m).is_ok(), "{:?}", m.exec.seen());
        // A number that names no device, or is not a number, is no medium.
        for bad in [
            "/dev/mapper/ventoy\n253:9\n",
            "/dev/mapper/ventoy\n../x\n",
            "/dev/mapper/ventoy\n",
        ] {
            write(r, &DEVICE_RECORD[1..], bad.as_bytes());
            assert_eq!(device(&m), None, "{bad}");
        }
    }

    /// The ISO of these tests kept as a file on a Ventoy stick, and its
    /// UUID: what `archisosearchuuid` names.
    const ISO_FILE: &str = "/run/simurvan/host/ISO/simurvan-2026.12.15-x86_64.iso";
    const ISO_UUID: &str = "2026-12-15-10-02-52-00";

    /// Loop device `name` attached (read-only with `ro`) to `file`, as the
    /// kernel shows it in sysfs; its node in /dev.
    fn attached(r: &Path, name: &str, file: &str, ro: bool) {
        write(r, &format!("dev/{name}"), b"");
        write(
            r,
            &format!("sys/block/{name}/loop/backing_file"),
            format!("{file}\n").as_bytes(),
        );
        write(
            r,
            &format!("sys/block/{name}/ro"),
            if ro { b"1\n" } else { b"0\n" },
        );
    }

    /// A live system under `r` after archiso's copytoram on a Ventoy stick
    /// (seen on hardware, release ISO v0.1.0-alpha.1): the initramfs found
    /// the ISO as a file and recorded loop0, which archiso's `umount -d`
    /// then let go. loop0's node stays, attached to nothing; loop1 is the
    /// live root's copy in RAM; the stick stays mounted at [`HOST_MOUNT`].
    fn after_copytoram(r: &Path, script: Script) -> Machine<Script> {
        write(r, "dev/loop0", b"");
        write(r, "sys/block/loop0/ro", b"0\n");
        attached(r, "loop1", "/run/archiso/copytoram/airootfs.sfs", true);
        write(r, "run/archiso/copytoram/airootfs.sfs", b"");
        write(r, &ISO_FILE[1..], b"");
        write(
            r,
            "proc/cmdline",
            format!("archisobasedir=arch archisosearchuuid={ISO_UUID} quiet splash\n").as_bytes(),
        );
        write(
            r,
            &DEVICE_RECORD[1..],
            format!("/dev/loop0\n7:0\n{}\n", &ISO_FILE[HOST_MOUNT.len() + 1..]).as_bytes(),
        );
        Machine {
            root: r.to_path_buf(),
            exec: script,
            arch: simurvan_system::Arch::X86_64,
        }
    }

    /// `losetup -r -f --show` of the ISO file, the kernel attaching it as
    /// `name`.
    fn reattach(script: Script, r: &Path, name: &'static str) -> Script {
        let r = r.to_path_buf();
        let call = format!("losetup -r -f --show {ISO_FILE}");
        script
            .effect(&call, move || attached(&r, name, ISO_FILE, true))
            .ok(&call, &format!("/dev/{name}\n"))
    }

    fn proved(script: Script, dev: &str, uuid: &str) -> Script {
        script.ok(
            &format!("blkid -p -o value -s UUID {dev}"),
            &format!("{uuid}\n"),
        )
    }

    /// ADR 0175: the loop device the initramfs recorded was let go by
    /// archiso's copytoram (`umount -d`). The ISO file is attached again,
    /// read-only, proved to be this boot's ISO, and mounted: not loop0,
    /// which no longer holds it ("can't read superblock" on hardware).
    #[test]
    fn an_iso_files_loop_let_go_by_copytoram_is_attached_again_and_proved() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let script = proved(
            reattach(Script::default(), r, "loop2"),
            "/dev/loop2",
            ISO_UUID,
        )
        .ok("mount -o ro /dev/loop2 /run/simurvan/medium-mnt", "");
        let m = after_copytoram(r, script);
        let md = mount(&m);
        assert!(md.is_ok(), "{:?} {:?}", md.err(), m.exec.seen());
        drop(md);
        assert_eq!(
            m.exec.seen(),
            [
                format!("losetup -r -f --show {ISO_FILE}"),
                "blkid -p -o value -s UUID /dev/loop2".to_owned(),
                "mount -o ro /dev/loop2 /run/simurvan/medium-mnt".to_owned(),
                "umount /run/simurvan/medium-mnt".to_owned(),
            ]
        );
    }

    /// The installer and the medium check each look for the medium, more
    /// than once: the file is attached once, then found attached.
    #[test]
    fn the_iso_file_attached_again_is_never_attached_twice() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let script = reattach(Script::default(), r, "loop0");
        let script = proved(
            proved(
                proved(script, "/dev/loop0", ISO_UUID),
                "/dev/loop0",
                ISO_UUID,
            ),
            "/dev/loop0",
            ISO_UUID,
        );
        let m = after_copytoram(r, script);
        for _ in 0..3 {
            assert_eq!(
                locate(&m),
                Ok(PathBuf::from("/dev/loop0")),
                "{:?}",
                m.exec.seen()
            );
        }
        let attaches = m
            .exec
            .seen()
            .iter()
            .filter(|c| c.starts_with("losetup"))
            .count();
        assert_eq!(attaches, 1, "{:?}", m.exec.seen());
    }

    /// Without copytoram the initramfs's own loop still holds the file,
    /// read-only: it is the medium, proved like any other, nothing attached.
    #[test]
    fn the_initramfs_loop_still_holding_the_iso_file_is_the_medium() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(r, proved(Script::default(), "/dev/loop0", ISO_UUID));
        attached(r, "loop0", ISO_FILE, true);
        assert_eq!(locate(&m), Ok(PathBuf::from("/dev/loop0")));
        assert_eq!(m.exec.seen(), ["blkid -p -o value -s UUID /dev/loop0"]);
    }

    /// loop0, let go, then taken by another file, or attached writable to
    /// this one: neither is the medium. The file is attached again.
    #[test]
    fn a_loop_holding_another_file_or_writable_is_never_the_medium() {
        for (file, ro) in [("/var/tmp/other.img", true), (ISO_FILE, false)] {
            let t = tempfile::tempdir().expect("temp dir");
            let r = t.path();
            let script = proved(
                reattach(Script::default(), r, "loop3"),
                "/dev/loop3",
                ISO_UUID,
            );
            let m = after_copytoram(r, script);
            attached(r, "loop0", file, ro);
            assert_eq!(
                locate(&m),
                Ok(PathBuf::from("/dev/loop3")),
                "{file} ro={ro}"
            );
        }
    }

    /// A file that is not this boot's ISO (another ISO put in its place,
    /// another build's) is let go again, and is no medium: nothing mounted.
    #[test]
    fn an_iso_file_with_another_uuid_is_let_go_and_no_medium() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let script = proved(
            reattach(Script::default(), r, "loop2"),
            "/dev/loop2",
            "2026-11-30-00-00-00-00",
        )
        .ok("losetup -d /dev/loop2", "");
        let m = after_copytoram(r, script);
        let err = mount(&m).err().expect("no medium");
        assert!(
            err.contains("not this boot's 2026-12-15-10-02-52-00"),
            "{err}"
        );
        assert_eq!(
            m.exec.seen().last().map(String::as_str),
            Some("losetup -d /dev/loop2")
        );
        assert!(
            !m.exec.seen().iter().any(|c| c.starts_with("mount")),
            "{:?}",
            m.exec.seen()
        );
    }

    /// No way to prove the file (no `archisosearchuuid`), a file that will
    /// not attach, or what losetup names is not a loop holding it: each is
    /// no medium, and says why.
    #[test]
    fn an_iso_file_that_cannot_be_attached_or_proved_is_no_medium() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(
            r,
            reattach(Script::default(), r, "loop2").ok("losetup -d /dev/loop2", ""),
        );
        write(r, "proc/cmdline", b"archisobasedir=arch quiet\n");
        let err = locate(&m).expect_err("no medium");
        assert!(err.contains("no archisosearchuuid"), "{err}");

        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(
            r,
            Script::default().fail(&format!("losetup -r -f --show {ISO_FILE}"), "No such file"),
        );
        let err = locate(&m).expect_err("no medium");
        assert!(err.contains("cannot attach the ISO file"), "{err}");

        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(
            r,
            Script::default().ok(&format!("losetup -r -f --show {ISO_FILE}"), "/dev/sda\n"),
        );
        let err = locate(&m).expect_err("no medium");
        assert!(
            err.contains("not a read-only loop device holding it"),
            "{err}"
        );
        assert_eq!(m.exec.seen().len(), 1, "{:?}", m.exec.seen());
    }

    /// The file is read only inside the stick's partition: a record naming
    /// anything else is no record, and nothing is run.
    #[test]
    fn a_record_naming_a_file_outside_the_stick_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(r, Script::default());
        for file in [
            "../../etc/shadow",
            "/etc/shadow",
            "ISO/../../x.iso",
            "ISO//x.iso",
        ] {
            write(
                r,
                &DEVICE_RECORD[1..],
                format!("/dev/loop0\n7:0\n{file}\n").as_bytes(),
            );
            let err = locate(&m).expect_err("no medium");
            assert!(
                err.contains("names no file inside /run/simurvan/host"),
                "{file}: {err}"
            );
        }
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    /// The file's name is kept as the stick has it (spaces too); the device
    /// and its number are read as before, trimmed.
    #[test]
    fn a_records_file_name_is_kept_as_the_stick_has_it() {
        assert_eq!(
            Record::parse(" /dev/loop0 \n7:0\nISO/Simurvan 2026 .iso\n"),
            Ok(Record {
                dev: "/dev/loop0",
                number: Some("7:0"),
                file: Some("ISO/Simurvan 2026 .iso"),
            })
        );
        assert_eq!(
            Record::parse("/dev/sdb\n8:16\n"),
            Ok(Record {
                dev: "/dev/sdb",
                number: Some("8:16"),
                file: None,
            })
        );
    }

    /// A record with an empty third line is a device of its own, read as
    /// the two-line records before ADR 0175.
    #[test]
    fn a_record_without_a_file_is_read_as_before() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        let m = after_copytoram(r, Script::default());
        write(r, "dev/sdb", b"");
        write(r, &DEVICE_RECORD[1..], b"/dev/sdb\n8:16\n\n");
        assert_eq!(locate(&m), Ok(PathBuf::from("/dev/sdb")));
        write(r, &DEVICE_RECORD[1..], b"/dev/gone\n\n\n");
        assert_eq!(
            locate(&m),
            Err("the medium the initramfs found, /dev/gone, is gone".to_owned())
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
    }

    /// A medium found again is mounted as whatever it is: an ISO 9660
    /// image, or the FAT copy of its files that Rufus' ISO mode writes.
    #[test]
    fn the_medium_is_mounted_as_whatever_file_system_it_has() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write(r, "dev/sdb1", b"");
        write(r, &DEVICE_RECORD[1..], b"/dev/sdb1\n");
        let m = Machine {
            root: r.to_path_buf(),
            exec: Script::default().ok("mount -o ro /dev/sdb1 /run/simurvan/medium-mnt", ""),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(mount(&m).is_ok(), "{:?}", m.exec.seen());
    }

    /// IC-6 (ADR 0130): the live root image is under archiso's directory
    /// for the medium's architecture, the live system's own: an `x86_64`
    /// medium's manifest must cover `arch/x86_64`, an aarch64 one's
    /// `arch/aarch64`, and neither passes for the other.
    #[test]
    fn the_root_image_is_under_the_live_systems_own_architecture() {
        assert_eq!(root_image(Arch::X86_64), ROOT_IMAGE);
        assert_eq!(live_layer(Arch::X86_64), "arch/x86_64/airootfs.layer");
        assert_eq!(root_image(Arch::Aarch64), "arch/aarch64/airootfs.sfs");
        assert_eq!(live_layer(Arch::Aarch64), "arch/aarch64/airootfs.layer");
        let h = "a".repeat(64);
        let x86 = format!("{h}  arch/x86_64/airootfs.sfs\n");
        let arm = format!("{h}  arch/aarch64/airootfs.sfs\n");
        assert!(Manifest::parse(Arch::X86_64, &x86).is_ok());
        assert!(Manifest::parse(Arch::Aarch64, &arm).is_ok());
        assert_eq!(
            Manifest::parse(Arch::Aarch64, &x86).err().as_deref(),
            Some("the manifest does not cover arch/aarch64/airootfs.sfs")
        );
        assert!(Manifest::parse(Arch::X86_64, &arm).is_err());
    }

    #[test]
    fn manifests_are_strict() {
        let h = "a".repeat(64);
        let ok = format!("{h}  {ROOT_IMAGE}\n{h}  EFI/BOOT/BOOTx64.EFI\n");
        assert_eq!(
            Manifest::parse(Arch::X86_64, &ok).map(|m| m.entries.len()),
            Ok(2)
        );
        for bad in [
            format!("{h}  EFI/x\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  {ROOT_IMAGE}\n"),
            format!("{h} {ROOT_IMAGE}\n"),
            format!("{h}  *{ROOT_IMAGE}\n"),
            format!("\\{h}  {ROOT_IMAGE}\n"),
            format!("{}  {ROOT_IMAGE}\n", "A".repeat(64)),
            format!("{}  {ROOT_IMAGE}\n", "a".repeat(63)),
            format!("{h}  {ROOT_IMAGE}\n{h}  /etc/passwd\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  a/../b\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  a//b\n"),
            format!("{h}  {ROOT_IMAGE}\n{h}  ./a\n"),
        ] {
            assert!(Manifest::parse(Arch::X86_64, &bad).is_err(), "{bad}");
        }
    }

    #[test]
    fn the_manifest_leaves_out_itself_and_matches_sha256sum() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        write(r, ROOT_IMAGE, b"abc");
        write(r, MANIFEST, b"old");
        write(r, SIGNATURE, b"old");
        let man = write_manifest(Arch::X86_64, r).unwrap_or_default();
        // sha256("abc"), as sha256sum prints it.
        assert_eq!(
            man,
            format!(
                "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  {ROOT_IMAGE}\n"
            )
        );
    }

    /// A boot image as xorriso leaves it on the ISO (checked against
    /// xorriso 1.5.6): the table written over the built image's at sector
    /// `lba`, its 40 reserved bytes zeroed.
    fn on_iso(built: &[u8], lba: u32) -> Vec<u8> {
        let mut img = built.to_vec();
        img[24..64].fill(0);
        let sum = img[64..].chunks(4).fold(0u32, |s, c| {
            let mut w = [0u8; 4];
            w[..c.len()].copy_from_slice(c);
            s.wrapping_add(u32::from_le_bytes(w))
        });
        let len = u32::try_from(img.len()).unwrap_or(u32::MAX);
        for (i, v) in [16, lba, len, sum].into_iter().enumerate() {
            img[8 + 4 * i..12 + 4 * i].copy_from_slice(&v.to_le_bytes());
        }
        img
    }

    fn built_boot_image() -> Vec<u8> {
        // syslinux's build leaves its own table in isolinux.bin: sector 16,
        // sector 0, the length, a checksum, then 0xdeadbeef words.
        let mut b: Vec<u8> = (0..38_914u32)
            .map(|i| u8::try_from((i * 31 + 7) % 256).unwrap_or(0))
            .collect();
        let mut img = on_iso(&b, 0);
        for w in img[24..64].chunks_mut(4) {
            w.copy_from_slice(&0xdead_beef_u32.to_le_bytes());
        }
        b = img;
        b
    }

    /// The medium of [`machine`], plus a boot image: as built when the
    /// manifest is written, then as `onmedium` makes it.
    fn with_boot_image(
        onmedium: impl Fn(&[u8]) -> Vec<u8>,
    ) -> Option<(Verdict, tempfile::TempDir)> {
        let (t, m) = machine(good_sig())?;
        let med = t.path().join(BOOTMNT.trim_start_matches('/'));
        let built = built_boot_image();
        write(&med, BOOT_INFO_TABLE_FILES[0], &built);
        write(
            &med,
            MANIFEST,
            write_manifest(Arch::X86_64, &med).ok()?.as_bytes(),
        );
        write(&med, BOOT_INFO_TABLE_FILES[0], &onmedium(&built));
        let (v, _) = run(&m);
        Some((v, t))
    }

    #[test]
    fn the_boot_information_table_xorriso_writes_is_good() {
        let (v, _t) = with_boot_image(|b| on_iso(b, 35)).expect("test fixture");
        assert!(matches!(v, Verdict::Good { files: 4, .. }), "{v:?}");
        // The table syslinux's build left is not one xorriso wrote.
        let (v, _t) = with_boot_image(<[u8]>::to_vec).expect("test fixture");
        assert!(
            matches!(&v, Verdict::Bad { detail, .. } if detail.contains("boot information table")),
            "{v:?}"
        );
    }

    type Corrupt = Box<dyn Fn(&[u8]) -> Vec<u8>>;

    #[test]
    fn a_boot_image_with_a_changed_byte_or_a_false_table_is_bad() {
        let cases: [(&str, Corrupt); 6] = [
            (
                "SHA-256 differs",
                Box::new(|b| {
                    let mut i = on_iso(b, 35);
                    i[2000] ^= 1;
                    // A forger who also fixes the checksum still fails the hash.
                    on_iso(
                        &{
                            i[8..64].fill(0);
                            i
                        },
                        35,
                    )
                }),
            ),
            (
                "checksum",
                Box::new(|b| {
                    let mut i = on_iso(b, 35);
                    i[2000] ^= 1;
                    i
                }),
            ),
            (
                "sector 16",
                Box::new(|b| {
                    let mut i = on_iso(b, 35);
                    i[8] = 17;
                    i
                }),
            ),
            ("system area", Box::new(|b| on_iso(b, 3))),
            (
                "length",
                Box::new(|b| {
                    let mut i = on_iso(b, 35);
                    i[16] ^= 4;
                    i
                }),
            ),
            (
                "zeros",
                Box::new(|b| {
                    let mut i = on_iso(b, 35);
                    i[40] = 1;
                    i
                }),
            ),
        ];
        for (want, f) in cases {
            let (v, _t) = with_boot_image(f).expect("test fixture");
            match &v {
                Verdict::Bad { file, detail } => {
                    assert_eq!(file, BOOT_INFO_TABLE_FILES[0]);
                    assert!(detail.contains(want), "{want}: {detail}");
                }
                other => unreachable!("{want}: {other:?}"),
            }
        }
    }

    #[test]
    fn a_boot_image_is_hashed_with_its_table_zeroed_and_nothing_else() {
        let t = tempfile::tempdir().expect("temp dir");
        write(t.path(), ROOT_IMAGE, b"abc");
        let root = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad  arch/x86_64/airootfs.sfs\n";
        let built = built_boot_image();
        write(t.path(), BOOT_INFO_TABLE_FILES[0], &on_iso(&built, 40));
        let man = write_manifest(Arch::X86_64, t.path()).unwrap_or_default();
        let mut zeroed = built.clone();
        zeroed[8..64].fill(0);
        let mut h = Sha256::new();
        h.update(&zeroed);
        assert_eq!(
            man,
            format!(
                "{root}{}  {}\n",
                hex(&h.finalize()),
                BOOT_INFO_TABLE_FILES[0]
            )
        );
        // Any other path is hashed whole, table or not.
        let other = on_iso(&built, 40);
        std::fs::remove_file(t.path().join(BOOT_INFO_TABLE_FILES[0])).ok();
        write(t.path(), "boot/syslinux/other.bin", &other);
        let man = write_manifest(Arch::X86_64, t.path()).unwrap_or_default();
        let mut h = Sha256::new();
        h.update(&other);
        assert_eq!(
            man,
            format!("{root}{}  boot/syslinux/other.bin\n", hex(&h.finalize()))
        );
    }

    #[test]
    fn a_too_short_or_too_big_boot_image_is_bad() {
        let (v, _t) = with_boot_image(|_| vec![0u8; 20]).expect("test fixture");
        assert!(
            matches!(&v, Verdict::Bad { detail, .. } if detail.contains("too short")),
            "{v:?}"
        );
        let (v, _t) = with_boot_image(|_| {
            vec![0u8; usize::try_from(BOOT_IMAGE_MAX + 1).unwrap_or(usize::MAX)]
        })
        .expect("test fixture");
        assert!(
            matches!(&v, Verdict::Bad { detail, .. } if detail.contains("too big")),
            "{v:?}"
        );
    }

    #[test]
    fn the_verdict_survives_its_file() {
        for v in [
            Verdict::Checking { done: 5, total: 10 },
            Verdict::Good {
                key: FPR.into(),
                signer: Signer::Other,
                files: 9,
            },
            Verdict::Good {
                key: RELEASE_PRIMARY_FPR.into(),
                signer: Signer::Release,
                files: 9,
            },
            Verdict::Bad {
                file: ROOT_IMAGE.into(),
                detail: "cannot be read (EIO)".into(),
            },
            Verdict::Off,
            Verdict::Unavailable {
                detail: "no medium".into(),
            },
        ] {
            assert_eq!(Verdict::parse(&v.render()), Some(v.clone()));
        }
        assert_eq!(Verdict::parse("state=maybe\n"), None);
        assert_eq!(Verdict::parse("state=checking\ndone=1\n"), None);
        assert_eq!(
            Verdict::parse(
                &Verdict::Bad {
                    file: "a\nstate=good".into(),
                    detail: "x".into()
                }
                .render()
            )
            .map(|v| v.allows_install()),
            Some(false)
        );
        assert_eq!(percent(1, 3), 33);
        assert_eq!(percent(0, 0), 0);
    }

    #[test]
    fn a_check_that_never_starts_is_unavailable_after_the_grace() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let now = std::time::Instant::now();
        let mut w = Watch::new(now);
        assert_eq!(w.verdict(&m, now), Verdict::Checking { done: 0, total: 0 });
        let then = now + START_GRACE;
        assert!(matches!(w.verdict(&m, then), Verdict::Unavailable { .. }));
        assert_eq!(publish(&m, &Verdict::Off), Ok(()));
        assert_eq!(w.verdict(&m, then), Verdict::Off);
    }

    fn checking(done: u64) -> Verdict {
        Verdict::Checking {
            done,
            total: 1 << 32,
        }
    }

    /// Audit RX-IN-2: a check that stalls (a read that never returns) is
    /// unavailable once it has said nothing new for [`SILENCE`]; the
    /// unattended install stops instead of waiting for ever, and the
    /// guided one says why it cannot install.
    #[test]
    fn a_check_that_falls_silent_is_unavailable() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let now = std::time::Instant::now();
        let mut w = Watch::new(now);
        assert_eq!(publish(&m, &checking(64 << 20)), Ok(()));
        assert_eq!(w.verdict(&m, now), checking(64 << 20));
        let quiet = now + std::time::Duration::from_secs(SILENCE.as_secs() - 1);
        assert_eq!(w.verdict(&m, quiet), checking(64 << 20));
        assert_eq!(
            w.verdict(&m, now + SILENCE),
            Verdict::Unavailable {
                detail: "the check stopped: no word from it for 5 minutes (systemctl status simurvan-medium-check)".into()
            }
        );
        assert!(!w.verdict(&m, now + SILENCE).allows_install());
        // A check that speaks again is followed again.
        assert_eq!(publish(&m, &checking(128 << 20)), Ok(()));
        assert_eq!(w.verdict(&m, now + SILENCE), checking(128 << 20));
    }

    /// A slow check that keeps writing is never cut short, however long
    /// it takes as a whole.
    #[test]
    fn a_slow_check_that_keeps_talking_is_followed_to_its_end() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let now = std::time::Instant::now();
        let mut w = Watch::new(now);
        let step = std::time::Duration::from_secs(SILENCE.as_secs() - 1);
        for i in 0..12u32 {
            assert_eq!(publish(&m, &checking(u64::from(i) << 26)), Ok(()));
            assert_eq!(w.verdict(&m, now + step * i), checking(u64::from(i) << 26));
        }
        assert_eq!(publish(&m, &Verdict::Off), Ok(()));
        assert_eq!(w.verdict(&m, now + step * 40), Verdict::Off);
    }

    /// A word that cannot be read is no reason to wait: it never becomes
    /// a verdict.
    #[test]
    fn a_word_that_cannot_be_read_is_unavailable() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let state = m.path(STATE);
        std::fs::create_dir_all(state.parent().expect("parent")).expect("run");
        std::fs::write(&state, "state=checking\ndone=a lot\n").expect("state");
        let now = std::time::Instant::now();
        assert_eq!(
            Watch::new(now).verdict(&m, now),
            Verdict::Unavailable {
                detail: "its word in /run/simurvan/medium cannot be read (systemctl status simurvan-medium-check)".into()
            }
        );
    }

    /// Audit RX-IN-2: a check killed before its verdict (out of memory, a
    /// signal) leaves "unavailable" through the service's last step, not
    /// "checking" for good; a verdict it wrote stays.
    #[test]
    fn a_check_that_ended_before_its_verdict_leaves_unavailable() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(publish(&m, &checking(64 << 20)), Ok(()));
        assert_eq!(stopped(&m, "signal"), Ok(()));
        assert_eq!(
            current(&m),
            Verdict::Unavailable {
                detail: "the check ended before its verdict (signal; journalctl -u simurvan-medium-check)".into()
            }
        );

        let bad = Verdict::Bad {
            file: MANIFEST.into(),
            detail: "cannot be read (Input/output error)".into(),
        };
        assert_eq!(publish(&m, &bad), Ok(()));
        assert_eq!(stopped(&m, "exit-code"), Ok(()));
        assert_eq!(current(&m), bad);
    }

    #[test]
    fn publish_then_current() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_path_buf(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert_eq!(current(&m), Verdict::Checking { done: 0, total: 0 });
        let v = Verdict::Good {
            key: FPR.into(),
            signer: Signer::Other,
            files: 1,
        };
        assert_eq!(publish(&m, &v), Ok(()));
        assert_eq!(current(&m), v);
        assert!(!m.path("/run/simurvan/.medium.tmp").exists());
    }

    // ADR 0146: which key signed, from gpgv's status lines alone.

    /// The release key's signing subkey (`RELEASE_SUBKEY_FPR`).
    const RELEASE_SUB: &str = "0885A0DEFBD3BC2118147A84C3400D97027FC2E2";

    /// gpgv's status for one good signature by `signing`, primary `primary`.
    fn status(word: &str, signing: &str, primary: &str) -> String {
        format!(
            "[GNUPG:] NEWSIG\n[GNUPG:] KEY_CONSIDERED {primary} 0\n[GNUPG:] SIG_ID x 2026-12-13 1797173536\n\
             [GNUPG:] {word} {} Simurvan Release <release@simurlabs.github.io>\n\
             [GNUPG:] VALIDSIG {signing} 2026-12-13 1797173536 0 4 0 22 10 00 {primary}\n",
            signing.get(24..).unwrap_or(signing)
        )
    }

    #[test]
    fn the_release_keys_subkey_is_the_release_key() {
        let s = signed(&status("GOODSIG", RELEASE_SUB, RELEASE_PRIMARY_FPR)).expect("good");
        assert_eq!(s.signer, Signer::Release);
        assert_eq!(s.key, RELEASE_PRIMARY_FPR);
    }

    #[test]
    fn the_release_primary_itself_is_the_release_key() {
        let s = signed(&status("GOODSIG", RELEASE_PRIMARY_FPR, RELEASE_PRIMARY_FPR)).expect("good");
        assert_eq!(s.signer, Signer::Release);
        // An older gpgv without the primary's field: the key itself.
        let old = format!(
            "[GNUPG:] GOODSIG F48E38ABAE38252A x\n[GNUPG:] VALIDSIG {RELEASE_PRIMARY_FPR} 2026-12-13 1797173536 0 4 0 22 10 00\n"
        );
        assert_eq!(signed(&old).map(|s| s.signer), Ok(Signer::Release));
    }

    #[test]
    fn another_key_is_good_but_not_the_release_key() {
        let s = signed(&status("GOODSIG", FPR, FPR)).expect("good");
        assert_eq!((s.signer, s.key.as_str()), (Signer::Other, FPR));
        // The release subkey's fingerprint as the signing key of another
        // primary (gpgv names the primary it checked the binding of).
        assert_eq!(
            signed(&status("GOODSIG", RELEASE_SUB, FPR)).map(|s| s.signer),
            Ok(Signer::Other)
        );
        // Without the primary's field, a subkey is only itself.
        let old = format!(
            "[GNUPG:] GOODSIG C3400D97027FC2E2 x\n[GNUPG:] VALIDSIG {RELEASE_SUB} 2026-12-13 1797173536 0 4 0 22 10 00\n"
        );
        assert_eq!(signed(&old).map(|s| s.signer), Ok(Signer::Other));
    }

    #[test]
    fn a_key_with_the_release_keys_short_or_long_id_is_not_the_release_key() {
        // Same last 16 digits (the long key ID F48E38ABAE38252A), and the
        // same last 8 (the short one): another fingerprint, another key.
        let long_id = "0000000000000000000000000000F48E38ABAE38252A"
            .get(4..)
            .expect("40 digits");
        assert_eq!(long_id.len(), 40);
        assert_ne!(long_id, RELEASE_PRIMARY_FPR);
        assert_eq!(
            signed(&status("GOODSIG", long_id, long_id)).map(|s| s.signer),
            Ok(Signer::Other)
        );
        // Lowercase is the same fingerprint (gpgv writes uppercase).
        let lower = RELEASE_PRIMARY_FPR.to_ascii_lowercase();
        assert_eq!(
            signed(&status("GOODSIG", RELEASE_SUB, &lower)).map(|s| s.signer),
            Ok(Signer::Release)
        );
        // The fingerprint and more, or a part of it, is no fingerprint.
        for spoof in [
            format!("{RELEASE_PRIMARY_FPR}00"),
            RELEASE_PRIMARY_FPR[..38].to_owned(),
            "F48E38ABAE38252A".to_owned(),
            "AE38252A".to_owned(),
            format!("{}G", &RELEASE_PRIMARY_FPR[..39]),
        ] {
            assert!(
                signed(&status("GOODSIG", RELEASE_SUB, &spoof)).is_err(),
                "{spoof}"
            );
            assert!(signed(&status("GOODSIG", &spoof, FPR)).is_err(), "{spoof}");
        }
        assert_eq!(Signer::of("F48E38ABAE38252A"), Signer::Other);
        assert_eq!(
            Signer::of(&lower),
            Signer::Other,
            "Signer::of takes gpgv's uppercase"
        );
    }

    #[test]
    fn a_user_id_that_reads_like_a_status_line_is_only_a_user_id() {
        // The user ID is the key's, so whoever made the key chose it; gpgv
        // escapes a line break in it, so it stays on GOODSIG's line.
        let st = format!(
            "[GNUPG:] NEWSIG\n[GNUPG:] GOODSIG 0123456789ABCDEF [GNUPG:] VALIDSIG {RELEASE_SUB} 2026-12-13 1 0 4 0 22 10 00 {RELEASE_PRIMARY_FPR}%0A\n\
             [GNUPG:] VALIDSIG {FPR} 2026-12-13 1797173536 0 4 0 22 10 00 {FPR}\n"
        );
        assert_eq!(signed(&st).map(|s| s.signer), Ok(Signer::Other));
    }

    #[test]
    fn an_expired_or_revoked_key_or_an_expired_signature_is_refused() {
        // gpgv exits 0 for each of them, with a VALIDSIG line.
        for (word, why) in [
            ("EXPKEYSIG", "expired"),
            ("REVKEYSIG", "revoked"),
            ("EXPSIG", "expired"),
        ] {
            for primary in [RELEASE_PRIMARY_FPR, FPR] {
                let e = signed(&status(word, RELEASE_SUB, primary)).expect_err(word);
                assert!(e.contains(why), "{word}: {e}");
            }
        }
    }

    #[test]
    fn a_bad_missing_or_doubled_signature_is_refused() {
        let good = status("GOODSIG", RELEASE_SUB, RELEASE_PRIMARY_FPR);
        for st in [
            String::new(),
            "[GNUPG:] NEWSIG\n[GNUPG:] BADSIG 0123456789ABCDEF x\n".to_owned(),
            "[GNUPG:] NEWSIG\n[GNUPG:] ERRSIG C3400D97027FC2E2 22 10 00 1 9 -\n[GNUPG:] NO_PUBKEY C3400D97027FC2E2\n".to_owned(),
            // A VALIDSIG with no GOODSIG, and a GOODSIG with no VALIDSIG.
            good.replace("GOODSIG", "NOTSIG"),
            good.lines()
                .filter(|l| !l.contains("VALIDSIG"))
                .collect::<Vec<_>>()
                .join("\n"),
            // Two signatures, one of them the release key's.
            format!("{good}{}", status("GOODSIG", FPR, FPR)),
            // Words gpgv never writes where a fingerprint goes.
            format!("[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG x 2026-12-13 1 0 4 0 22 10 00 {RELEASE_PRIMARY_FPR}\n"),
            "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG\n".to_owned(),
            // Human text is never read.
            format!("gpgv: Good signature from \"Simurvan Release\"\nPrimary key fingerprint: {RELEASE_PRIMARY_FPR}\n"),
        ] {
            assert!(signed(&st).is_err(), "{st}");
        }
    }

    #[test]
    fn the_release_verdict_says_so_and_another_key_is_warned() {
        let release = Verdict::Good {
            key: RELEASE_PRIMARY_FPR.into(),
            signer: Signer::Release,
            files: 31,
        };
        let other = Verdict::Good {
            key: FPR.into(),
            signer: Signer::Other,
            files: 31,
        };
        assert!(release.is_release() && release.allows_install());
        assert!(!other.is_release() && other.allows_install());
        assert!(
            release.summary().contains(
                "signed by Simurvan's release key 8D349A107C5C2F7E9AB34F84F48E38ABAE38252A"
            )
        );
        let s = other.summary();
        assert!(
            s.contains(FPR) && s.contains("not Simurvan's release key"),
            "{s}"
        );
        assert!(!Verdict::Off.is_release());
        // A record that says release for another key is another key's; one
        // from before the signer was written down too.
        let forged = other.render().replace("signer=other", "signer=release");
        assert_eq!(Verdict::parse(&forged), Some(other.clone()));
        let before = format!("state=good\nkey={RELEASE_PRIMARY_FPR}\nfiles=31\n");
        assert!(matches!(
            Verdict::parse(&before),
            Some(Verdict::Good {
                signer: Signer::Other,
                ..
            })
        ));
    }

    #[test]
    fn a_medium_signed_by_the_release_keys_subkey_is_the_release_medium() {
        let s = Script::default().ok("gpgv", &status("GOODSIG", RELEASE_SUB, RELEASE_PRIMARY_FPR));
        let (_t, m) = machine(s).expect("test fixture");
        let v = run(&m).0;
        assert!(v.is_release(), "{v:?}");
        assert!(matches!(&v, Verdict::Good { key, files: 3, .. } if key == RELEASE_PRIMARY_FPR));
    }

    #[test]
    fn a_medium_signed_by_an_expired_key_is_bad_and_nothing_is_hashed() {
        let s = Script::default().ok(
            "gpgv",
            &status("EXPKEYSIG", RELEASE_SUB, RELEASE_PRIMARY_FPR),
        );
        let (_t, m) = machine(s).expect("test fixture");
        let (v, steps) = run(&m);
        assert!(
            matches!(&v, Verdict::Bad { file, detail } if file == MANIFEST && detail.contains("expired")),
            "{v:?}"
        );
        assert!(!v.allows_install());
        assert!(steps.is_empty(), "{steps:?}");
    }

    /// The release key is written in three places; they are one key.
    #[test]
    fn the_release_key_compiled_in_is_the_one_repo_conf_and_install_md_name() {
        let conf = include_str!("../../../packaging/repo.conf");
        let named: Vec<&str> = conf
            .lines()
            .filter_map(|l| l.strip_prefix("RELEASE_PRIMARY_FPR="))
            .collect();
        assert_eq!(named, [RELEASE_PRIMARY_FPR]);
        let grouped: Vec<String> = RELEASE_PRIMARY_FPR
            .as_bytes()
            .chunks(4)
            .map(|c| String::from_utf8_lossy(c).into_owned())
            .collect();
        let grouped = format!("{}  {}", grouped[..5].join(" "), grouped[5..].join(" "));
        let install = include_str!("../../../docs/INSTALL.md");
        assert!(
            install.contains(&grouped),
            "docs/INSTALL.md lacks {grouped}"
        );
        assert_eq!(RELEASE_PRIMARY_FPR.len(), 40);
        assert!(
            RELEASE_PRIMARY_FPR
                .bytes()
                .all(|b| b.is_ascii_digit() || (b'A'..=b'F').contains(&b))
        );
    }
}
