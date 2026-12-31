//! The install, step by step. Every command goes through [`Exec`], every
//! file through the [`Machine`]'s root, so the whole sequence runs in tests
//! against a script. Each step can be run again from the start on the same
//! disk: the first one erases it.

use crate::disks::{ESP_NAME, ESP_NAME_UNFINISHED, ROOT_NAME, ROOT_NAME_UNFINISHED};
use crate::events::{Journal, Record, State};
use crate::plan::{Confirmed, SUBVOLUMES, Target};
use crate::regions;
use crate::secret::write_secret;
use crate::{Error, step_err};
use simurvan_system::limine::{self, KernelFiles};
use simurvan_system::{Exec, Machine};
use std::path::{Path, PathBuf};

/// Where things are on the live ISO.
#[derive(Debug, Clone)]
pub struct Env {
    /// `/usr/local/share/simurvan`: packages, `packaging/`, `rootfs/`.
    pub share: PathBuf,
    /// Where the new system is mounted.
    pub mnt: String,
    /// Scratch space on the live system (RAM), root's alone (0700): the
    /// LUKS passphrase, the recovery key and the password pass through it
    /// (audit IC-10).
    pub work: PathBuf,
    /// The architecture the hardware table is read for (ADR 0042): this
    /// build's own; tests name the recorded machine's.
    pub arch: String,
    /// How long to wait before each further try of `[simurvan-nonfree]`'s
    /// database (`pacman -Sy`) when one fails: a publish replaces the
    /// database and its signature one after the other, so a read between
    /// them fails for a few seconds, as a brief network drop does. Two
    /// more tries by default; tests wait nothing.
    pub sync_retry: Vec<std::time::Duration>,
}

impl Default for Env {
    fn default() -> Self {
        Self {
            share: PathBuf::from("/usr/local/share/simurvan"),
            mnt: "/mnt".into(),
            // Under /run (a tmpfs only root can write to), never under
            // world-writable /tmp, where anyone could make the folder or a
            // link in it first (audit IC-10).
            work: PathBuf::from("/run/simurvan/install"),
            arch: std::env::consts::ARCH.to_owned(),
            sync_retry: vec![
                std::time::Duration::from_secs(3),
                std::time::Duration::from_secs(10),
            ],
        }
    }
}

/// The steps, in order, as the interface lists them.
pub const STEPS: [&str; 12] = [
    "Use Simurvan's package snapshot",
    "Prepare the disk",
    "Partition",
    "Make the file systems",
    "Btrfs subvolumes",
    "Get the base system",
    "Install the base system",
    "Configure the system",
    "Create the user",
    "Add Simurvan",
    "Install Limine",
    "Check the new system",
];

/// Progress the interface shows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Event {
    Start(usize, &'static str),
    Done(usize),
    Note(String),
    /// One line of what the current step is doing (a command it runs, a
    /// line that command printed, a file it writes): the installer's
    /// details view. Never written to the journal.
    Detail(String),
    /// How far the current step is, done of total in the step's own unit
    /// (bytes copied): the installer's bar and time left. Never journaled.
    Progress(u64, u64),
}

// The base set (ADR 0222): defined once in simurvan-system, where
// `simurvan update` holds every installed machine to it too.
pub use simurvan_system::baseline::{
    BASE_KERNEL, BASE_TOOLS, DEVELOPER, base_packages, package_list,
};

/// Kernel options beyond the root: a quiet boot to the login screen (ADR 0014).
///
/// `fbcon=nodefer`, as on the live ISO: the framebuffer console is bound
/// when the DRM driver loads, so udev's console setup runs once, early,
/// and not again when Arch's deferred take-over happens later, which can
/// meet tty1 as the login screen takes it (EIO from loadkeys, a failed
/// systemd-vconsole-setup seen in the ISO E2E on 2026-12-02).
///
/// `initramfs_async=0` (ADR 0034): the initramfs is whole before init
/// runs, so Plymouth never starts on a half-unpacked one and loses the
/// passphrase prompt to the text console.
///
/// `vt.default_red=26 vt.default_grn=29 vt.default_blu=36` (ADR 0040, ADR
/// 0070): the console's black is the boot screen's night, Zafaran night, so
/// the console the kernel shows before the login screen is not black.
///
/// `udev.log_level=3 systemd.show_status=false` (ADR 0180): nothing of
/// udev's or systemd's is ever written on the screen, in the initramfs or
/// after it (the plain names apply in both): with no boot screen in front
/// of it, the console between the firmware's logo and the login screen is
/// the night alone. Emergency mode and a passphrase asked without Plymouth
/// still speak; a status line of a slow start does not.
pub const QUIET: &str = "quiet loglevel=3 udev.log_level=3 systemd.show_status=false vt.global_cursor_default=0 fbcon=nodefer initramfs_async=0 vt.default_red=26 vt.default_grn=29 vt.default_blu=36";

/// The boot screen (ADR 0180), only where something is asked before the
/// login screen: an encrypted root's passphrase (ADR 0024) is asked in
/// Plymouth's field (ADR 0072, 0179). Plymouth shows nothing until it asks
/// ([`PLYMOUTHD_CONF`]'s `ShowDelay`).
pub const BOOT_SCREEN: &str = "splash";

/// No boot screen at all (ADR 0180): with nothing to ask before the login
/// screen, the firmware's logo gives way to the night and the login screen,
/// Simurvan's own first picture. Plymouth's units in the initramfs and in
/// the system skip themselves on it (`ConditionKernelCommandLine`), and
/// Simurvan's drop-ins skip `plymouth-quit` and `plymouth-quit-wait` too,
/// so greetd waits on none of them.
pub const NO_BOOT_SCREEN: &str = "plymouth.enable=0";

/// Plymouth's settings on the installed system. `DeviceScale=1` (ADR
/// 0083): laid out in the screen's own pixels, as on the live ISO (ADR
/// 0070); Plymouth's own scale would draw the bird and the passphrase's
/// field at half the pixels and stretch them on a high-DPI screen; the script
/// sizes everything from the screen's height. `ShowDelay=30` (ADR 0180):
/// Plymouth runs only to ask an encrypted root's passphrase, and an ask
/// shows it at once (plymouthd cancels a pending delay for it), so nothing
/// is drawn before the ask; a boot that asks nothing and is still going
/// after 30 s shows the bird, not a silent night.
pub const PLYMOUTHD_CONF: &str = "[Daemon]\nTheme=simurvan\nShowDelay=30\nDeviceScale=1\n";

/// The name the encrypted root is opened as (ADR 0024).
pub const MAPPER: &str = "simurvan";

/// The recovery key of the install just made (encrypted installs only),
/// on the live system's tmpfs: the installer shows it once, at the end; it
/// is never journaled, logged or written to the new system.
pub const RECOVERY_KEY: &str = "/run/simurvan/recovery-key";

/// A recovery key: 8 groups of 6 digits (about 159 bits), typed at the
/// passphrase prompt exactly as shown, dashes included.
///
/// # Errors
///
/// Says why the kernel's random numbers could not be read.
pub fn new_recovery_key() -> Result<String, String> {
    use std::io::Read;
    let mut f = std::fs::File::open("/dev/urandom").map_err(|e| e.to_string())?;
    let mut digits = String::with_capacity(48);
    let mut buf = [0u8; 64];
    while digits.len() < 48 {
        f.read_exact(&mut buf).map_err(|e| e.to_string())?;
        // 250 = 25 * 10: no digit more likely than another.
        for b in buf.iter().filter(|b| **b < 250) {
            if digits.len() < 48 {
                digits.push(char::from(b'0' + b % 10));
            }
        }
    }
    Ok(digits
        .as_bytes()
        .chunks(6)
        .map(|c| String::from_utf8_lossy(c).into_owned())
        .collect::<Vec<_>>()
        .join("-"))
}

/// btrfs compression while the image is unpacked (ADR 0051): zstd level 1
/// in btrfs's 128 KiB pieces took a third less processor time than level 3
/// for 4 % more space (1115 MiB of /usr, measured for the ADR), on the one
/// write of the whole system the install makes. It reads back the same:
/// the level is only how hard the writer tried.
pub const INSTALL_COMPRESS: &str = "compress=zstd:1";
/// The compression the installed system keeps (fstab): zstd at btrfs's
/// default level, 3, as before ADR 0051.
pub const SYSTEM_COMPRESS: &str = "compress=zstd";

/// The initramfs (ADR 0023 decision 5, ADR 0024 decision 4): mkinitcpio's
/// systemd-based default, and for an encrypted root `sd-encrypt` with
/// Plymouth to ask its passphrase. With nothing to ask, no Plymouth (ADR
/// 0180): no boot screen to start, and a smaller image to unpack. Written
/// as a drop-in, so the package's own mkinitcpio.conf stays.
pub fn hooks(encrypt: bool) -> String {
    if encrypt {
        "# Written by simurvan-installer (ADR 0023, 0024, 0180).\nHOOKS=(base systemd plymouth autodetect microcode modconf kms keyboard sd-vconsole block sd-encrypt filesystems fsck)\n".to_owned()
    } else {
        "# Written by simurvan-installer (ADR 0023, 0180).\nHOOKS=(base systemd autodetect microcode modconf kms keyboard sd-vconsole block filesystems fsck)\n".to_owned()
    }
}

/// The kernel command line: the root by file system UUID, or the LUKS
/// container opened by `sd-encrypt` (ADR 0024), asking again after a
/// mistyped passphrase for as long as it takes (`tries=0`) instead of
/// dropping to an emergency shell after three. The boot screen only for
/// the passphrase ([`BOOT_SCREEN`], [`NO_BOOT_SCREEN`]; ADR 0180).
pub fn cmdline(root_uuid: &str, luks_uuid: Option<&str>) -> String {
    match luks_uuid {
        Some(l) => format!(
            "rd.luks.name={l}={MAPPER} rd.luks.options=tries=0 root=/dev/mapper/{MAPPER} rw rootflags=subvol=@ {QUIET} {BOOT_SCREEN}"
        ),
        None => format!("root=UUID={root_uuid} rw rootflags=subvol=@ {QUIET} {NO_BOOT_SCREEN}"),
    }
}

fn run<E: Exec>(
    m: &Machine<E>,
    step: &'static str,
    program: &str,
    args: &[&str],
) -> Result<String, Error> {
    m.exec.output(program, args).map_err(step_err(step))
}

fn chroot<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    step: &'static str,
    args: &[&str],
) -> Result<String, Error> {
    let mut a = vec![env.mnt.as_str()];
    a.extend_from_slice(args);
    run(m, step, "arch-chroot", &a)
}

/// [`chroot`] with `input` on the program's standard input: for a secret,
/// which a command line would show every process on the machine (audit
/// IC-9).
fn chroot_with_input<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    step: &'static str,
    args: &[&str],
    input: &str,
) -> Result<String, Error> {
    let mut a = vec![env.mnt.as_str()];
    a.extend_from_slice(args);
    m.exec
        .output_with_input("arch-chroot", &a, input.as_bytes())
        .map_err(step_err(step))
}

fn write(
    m: &Machine<impl Exec>,
    env: &Env,
    step: &'static str,
    abs: &str,
    text: &str,
) -> Result<(), Error> {
    let p = m.path(&format!("{}{abs}", env.mnt));
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(|e| Error::Step {
            step,
            message: format!("{}: {e}", d.display()),
        })?;
    }
    std::fs::write(&p, text).map_err(|e| Error::Step {
        step,
        message: format!("{}: {e}", p.display()),
    })
}

/// The package list: [`BASE`], [`DEVELOPER`] and the lines of
/// `packages/base.txt`.
///
/// # Errors
///
/// Fails when the list on the ISO is missing.
pub fn packages<E: Exec>(m: &Machine<E>, env: &Env) -> Result<Vec<String>, Error> {
    let p = m.path(&env.share.join("packages/base.txt").to_string_lossy());
    let text = std::fs::read_to_string(&p).map_err(|e| Error::Step {
        step: STEPS[6],
        message: format!("{}: {e}", p.display()),
    })?;
    Ok(package_list(m.arch, &text))
}

/// Whether the new system at `root` has the package file `file`
/// (`NAME-VER-REL-ARCH.pkg.tar.*`) installed at exactly that version: its
/// entry `NAME-VER-REL` in pacman's local database.
fn installed_build(root: &Path, file: &str) -> bool {
    let Some((base, _)) = file.split_once(".pkg.tar.") else {
        return false;
    };
    let Some((nvr, arch)) = base.rsplit_once('-') else {
        return false;
    };
    if arch.is_empty() || nvr.matches('-').count() < 2 || nvr.contains('/') {
        return false;
    }
    root.join("var/lib/pacman/local")
        .join(nvr)
        .join("desc")
        .is_file()
}

/// A package file shipped on the ISO, by name prefix (`simurvan-keyring-`).
/// Its `.sig`, when there is one, is left out: most of these files are
/// built by the ISO job, which holds no signing key, and all of them are
/// trusted through the medium's signed manifest, as this installer is
/// (ADR 0152, audit IC-18). One that is missing, or two builds that cannot
/// be compared, stop `step`: the step that needs it (audit RX-IN-5).
fn iso_pkg<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    step: &'static str,
    prefix: &str,
) -> Result<PathBuf, Error> {
    let dir = m.path(&env.share.join("pkgs").to_string_lossy());
    let mut found: Vec<PathBuf> = std::fs::read_dir(&dir)
        .map_err(|e| Error::Step {
            step,
            message: format!("{}: {e}", dir.display()),
        })?
        .filter_map(Result::ok)
        .map(|e| e.path())
        .filter(|p| {
            let n = p
                .file_name()
                .map(|n| n.to_string_lossy().into_owned())
                .unwrap_or_default();
            n.starts_with(prefix)
                && n[prefix.len()..].starts_with(|c: char| c.is_ascii_digit())
                && n.contains(".pkg.tar.")
                && !std::path::Path::new(&n)
                    .extension()
                    .is_some_and(|e| e.eq_ignore_ascii_case("sig"))
        })
        .collect();
    found.sort();
    // Two builds on one medium (audit IL-10): the newer version by
    // pacman's own order (`vercmp`), never the name that sorts last
    // (`0.9` after `0.10`). One that cannot be compared stops the step.
    let version = |p: &Path| {
        let n = p.file_name()?.to_str()?.strip_prefix(prefix)?;
        let (versioned, _) = n.split_once(".pkg.tar.")?;
        Some(versioned.rsplit_once('-')?.0.to_owned())
    };
    let mut newest: Option<PathBuf> = None;
    for p in found {
        let Some(best) = &newest else {
            newest = Some(p);
            continue;
        };
        let order = version(&p)
            .zip(version(best))
            .and_then(|(a, b)| m.exec.output("vercmp", &[&a, &b]).ok())
            .and_then(|o| o.trim().parse::<i32>().ok());
        match order {
            Some(c) if c > 0 => newest = Some(p),
            Some(_) => {}
            None => {
                return Err(Error::Step {
                    step,
                    message: format!(
                        "this ISO carries two builds of {prefix}…, {} and {}, and their versions cannot be compared",
                        best.display(),
                        p.display()
                    ),
                });
            }
        }
    }
    newest.ok_or_else(|| Error::Step {
        step,
        message: format!("the {prefix}… package is missing from this ISO"),
    })
}

/// Step 5 without an image (ADR 0019): every package into the new
/// system's own cache first, the archive behind each mirror.
fn download<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    mnt: &str,
    fr: &str,
    conf: Option<&str>,
    pkgs: &[String],
) -> Result<(), Error> {
    let fetch = env.share.join("packaging/pacman-fetch.sh");
    let cache = format!("{mnt}/var/cache/pacman/pkg");
    let mut args = vec![fetch.to_str().unwrap_or_default()];
    // With [simurvan-nonfree] (ADR 0043): the configuration that reads it.
    if let Some(c) = conf {
        args.extend(["--config", c]);
    }
    args.extend(["--root", fr, "--cachedir", &cache]);
    args.extend(pkgs.iter().map(String::as_str));
    run(m, STEPS[5], "bash", &args)?;
    Ok(())
}

/// The empty root pacman-fetch and the package check resolve against: no
/// package installed, the live system's fresh package lists.
fn fetch_root<E: Exec>(m: &Machine<E>, work: &Path) -> Result<String, Error> {
    let fetch_root = work.join("fetch-root");
    run(
        m,
        STEPS[5],
        "mkdir",
        &[
            "-p",
            &fetch_root.join("var/lib/pacman/local").to_string_lossy(),
        ],
    )?;
    run(
        m,
        STEPS[5],
        "cp",
        &[
            "-a",
            "/var/lib/pacman/sync",
            &fetch_root.join("var/lib/pacman/").to_string_lossy(),
        ],
    )?;
    Ok(fetch_root.to_string_lossy().into_owned())
}

/// Whether pacman can install `pkgs` with the base set, in one transaction
/// on an empty root (`pacman -Sp`: the packages exist in the snapshot, their
/// dependencies resolve, nothing conflicts), without downloading anything.
fn resolvable<E: Exec>(
    m: &Machine<E>,
    fr: &str,
    base: &[String],
    pkgs: &[String],
) -> Result<(), String> {
    let mut args = vec!["-Sp", "--root", fr, "--print-format", "%n", "--"];
    args.extend(base.iter().chain(pkgs).map(String::as_str));
    m.exec
        .output("pacman", &args)
        .map(|_| ())
        .map_err(|e| first_line(&e.to_string()))
}

/// What went wrong in a step, without the step's name (the note says
/// what it was doing), first line only.
fn why(e: &Error) -> String {
    match e {
        Error::Step { message, .. } => first_line(message),
        other => first_line(&other.to_string()),
    }
}

/// The first line of a message, for a note.
fn first_line(s: &str) -> String {
    s.lines()
        .map(str::trim)
        .find(|l| !l.is_empty())
        .unwrap_or("failed")
        .to_owned()
}

/// The pacman configuration of an install that reads `[simurvan-nonfree]`
/// (ADR 0043), in the install's scratch space: the live system's, and the
/// section `pacman-repo.sh --print-nonfree` gives.
pub const NONFREE_CONF: &str = "pacman-nonfree.conf";

/// `[simurvan-nonfree]` as this install reads it.
struct Nonfree {
    /// The pacman configuration with the section ([`NONFREE_CONF`]).
    conf: String,
    /// Its `Server`.
    server: String,
}

/// The most telling line of a refusal by pacman: the dependency it could
/// not satisfy, the target it did not find, the conflict; else the first.
fn pacman_reason(e: &str) -> String {
    const TELLING: [&str; 5] = [
        "unable to satisfy dependency",
        "breaks dependency",
        "target not found",
        "conflict",
        "signature",
    ];
    e.lines()
        .map(str::trim)
        .find(|l| TELLING.iter().any(|t| l.contains(t)))
        .map_or_else(|| first_line(e), |l| l.trim_start_matches(":: ").to_owned())
}

/// Read `[simurvan-nonfree]` for this install (ADR 0043): its section from
/// repo.conf (the channel must have it), the repository key trusted by the
/// live system (the medium's simurvan-keyring, so pacstrap's new keyring
/// takes it too), and its signed database synced into the fetch root.
///
/// # Errors
///
/// Says why the repository cannot be read; the rows that need it wait.
fn nonfree_setup<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    fr: &str,
    work: &Path,
) -> Result<Nonfree, String> {
    let repo_sh = env.share.join("packaging/pacman-repo.sh");
    let section = m
        .exec
        .output("bash", &[&repo_sh.to_string_lossy(), "--print-nonfree"])
        .map_err(|e| {
            format!(
                "[simurvan-nonfree] is not offered to this install: {}",
                pacman_reason(&e.to_string())
            )
        })?;
    let server = section
        .lines()
        .find_map(|l| {
            let (k, v) = l.split_once('=')?;
            (k.trim() == "Server").then(|| v.trim().to_owned())
        })
        .filter(|s| s.starts_with("https://"))
        .ok_or("[simurvan-nonfree] has no https server in repo.conf")?;
    if !section
        .lines()
        .any(|l| l.trim() == "SigLevel = Required DatabaseRequired")
    {
        return Err("[simurvan-nonfree] is not signature-checked in repo.conf: not read".into());
    }
    let live = std::fs::read_to_string(m.path("/etc/pacman.conf"))
        .map_err(|e| format!("the live system's /etc/pacman.conf: {e}"))?;
    let conf = work.join(NONFREE_CONF);
    std::fs::write(
        &conf,
        format!(
            "{}\n\n# [simurvan-nonfree] for this install's transaction (ADR 0043).\n{}\n",
            live.trim_end(),
            section.trim_end()
        ),
    )
    .map_err(|e| format!("{}: {e}", conf.display()))?;
    let conf = conf.to_string_lossy().into_owned();
    // The key the repository and its packages are signed with.
    let keyring = iso_pkg(m, env, STEPS[5], "simurvan-keyring-").map_err(|e| why(&e))?;
    m.exec
        .output(
            "pacman",
            &["-U", "--noconfirm", "--needed", &keyring.to_string_lossy()],
        )
        .map_err(|e| {
            format!(
                "the repository key could not be trusted: {}",
                first_line(&e.to_string())
            )
        })?;
    // Tried again after each of `env.sync_retry`: what failed may be a
    // publish between the database and its signature (audit SH-8), or the
    // network for a moment. The last failure is the one said.
    let mut waits = env.sync_retry.iter();
    let mut tries = 1;
    while let Err(e) = m
        .exec
        .output("pacman", &["--config", &conf, "--root", fr, "-Sy"])
    {
        let Some(wait) = waits.next() else {
            return Err(format!(
                "[simurvan-nonfree] could not be read ({server}): {}{}",
                pacman_reason(&e.to_string()),
                if tries > 1 {
                    format!(" (tried {tries} times)")
                } else {
                    String::new()
                }
            ));
        };
        std::thread::sleep(*wait);
        tries += 1;
    }
    Ok(Nonfree { conf, server })
}

/// Whether pacman takes a row's packages from `[simurvan-nonfree]` with the
/// base set, in one transaction on the empty fetch root; the linux of that
/// transaction when it does. The modules depend on exactly one linux
/// (`linux=VERSION`), so pacman refuses them unless that is the linux this
/// install installs: such a refusal says there is no build for it yet.
fn nonfree_resolvable<E: Exec>(
    m: &Machine<E>,
    nf: &Nonfree,
    fr: &str,
    base: &[String],
    pkgs: &[String],
) -> Result<String, String> {
    let mut args = vec![
        "--config",
        nf.conf.as_str(),
        "-Sp",
        "--root",
        fr,
        "--print-format",
        "%n %v",
        "--",
    ];
    args.extend(base.iter().chain(pkgs).map(String::as_str));
    let out = m.exec.output("pacman", &args).map_err(|e| {
        let r = pacman_reason(&e.to_string());
        if r.contains("'linux=") {
            format!("no build for this install's linux in [simurvan-nonfree] yet (pacman: {r})")
        } else {
            format!("refused by pacman: {r}")
        }
    })?;
    out.lines()
        .find_map(|l| l.trim().strip_prefix("linux ").map(str::to_owned))
        .ok_or_else(|| "pacman's transaction has no linux: not taken".into())
}

/// What the hardware plan adds to pacstrap (ADR 0042 H2a): every row's
/// packages checked with the base set at once, and when that is refused,
/// row by row, so one row pacman cannot take never holds back the others,
/// nor the base set. A row with `[simurvan-nonfree]` packages (ADR 0043) is
/// checked on its own, with that repository read; the configuration that
/// reads it comes back when such a row applies, for the download and
/// pacstrap.
fn decide_pacstrap<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    fr: &str,
    work: &Path,
    hw: &Hardware,
    arch: &str,
    base: &[String],
) -> (crate::hardware_install::Decision, Option<String>) {
    use crate::hardware_install::{Checks, Decision, NonfreeRepo, Source};
    let (table, plan) = match hw {
        Ok(tp) => tp,
        Err(why) => return (Decision::unavailable(arch, Source::Pacstrap, why), None),
    };
    let rows: Vec<&crate::hardware_plan::Row> = plan
        .fired
        .iter()
        .filter_map(|f| table.rows.iter().find(|r| r.id == f.row))
        .collect();
    // Only rows that can apply: a row waiting for [simurvan] packages
    // (`simurvan`) brings none of its own either; a nonfree row is checked
    // on its own.
    let all: Vec<String> = rows
        .iter()
        .filter(|r| r.simurvan.is_empty() && r.nonfree.is_empty())
        .flat_map(|r| r.packages.iter())
        .filter(|p| !base.contains(p))
        .cloned()
        .collect::<std::collections::BTreeSet<_>>()
        .into_iter()
        .collect();
    let together = all.is_empty() || resolvable(m, fr, base, &all).is_ok();
    // [simurvan-nonfree], read only when a row that can apply needs it.
    let nonfree = rows
        .iter()
        .any(|r| r.simurvan.is_empty() && !r.nonfree.is_empty())
        .then(|| nonfree_setup(m, env, fr, work));
    let mut linux: Option<String> = None;
    let mut d = Decision::decide(
        table,
        plan.clone(),
        arch,
        Source::Pacstrap,
        base,
        &mut Checks {
            arch: &mut |row| {
                if together {
                    Ok(())
                } else {
                    resolvable(m, fr, base, row).map_err(|e| format!("refused by pacman: {e}"))
                }
            },
            nonfree: &mut |missing, nf| match &nonfree {
                Some(Ok(n)) => {
                    let pkgs: Vec<String> = missing.iter().chain(nf).cloned().collect();
                    nonfree_resolvable(m, n, fr, base, &pkgs).map(|l| {
                        linux = Some(l);
                    })
                }
                Some(Err(why)) => Err(why.clone()),
                None => Err("[simurvan-nonfree] was not read".into()),
            },
        },
    );
    match nonfree {
        Some(Ok(n)) if !d.nonfree.is_empty() => {
            d.nonfree_repo = Some(NonfreeRepo {
                server: n.server,
                linux,
                in_pacman_conf: false,
            });
            (d, Some(n.conf))
        }
        _ => (d, None),
    }
}

/// The timer that installs, on the first boot with a network, the rows
/// the install left for later (ADR 0045).
pub const HARDWARE_LATER_TIMER: &str = "simurvan-hardware-later.timer";

/// Install `added` from the medium's driver cache into the new system at
/// `mnt` (ADR 0045): each file the packages need, with its signature,
/// copied into the new system's own cache and checked against the signed
/// manifest, then one `pacman -U` in the new system that requires every
/// package's signature and reads no repository. Returns the packages
/// installed from the cache. Nothing is half done: pacman's transaction is
/// whole or nothing, and a file that is not as built stops it before.
fn from_cache<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    mnt: &str,
    c: &crate::driver_cache::Cache,
    added: &[String],
    progress: &mut dyn FnMut(Event),
) -> Result<Vec<String>, String> {
    use crate::driver_cache::{CONF_PATH, PACMAN_CONF, PKG_DIR};
    let files = c
        .index
        .files_for(added)
        .map_err(|lack| format!("the cache lacks {}", lack.join(", ")))?;
    let names: Vec<String> = files.iter().map(|(n, _)| n.clone()).collect();
    let list: Vec<String> = files.iter().map(|(_, f)| f.clone()).collect();
    let bytes = c.copy(&list, &m.path(&format!("{mnt}{PKG_DIR}")))?;
    progress(Event::Note(format!(
        "hardware: {} packages ({} MiB) from the medium's driver cache, checked: {}",
        names.len(),
        bytes >> 20,
        names.join(", ")
    )));
    write(m, env, STEPS[6], CONF_PATH, PACMAN_CONF).map_err(|e| e.to_string())?;
    let paths: Vec<String> = list.iter().map(|f| format!("{PKG_DIR}/{f}")).collect();
    let mut args = vec![
        "pacman",
        "--config",
        CONF_PATH,
        "-U",
        "--noconfirm",
        "--needed",
    ];
    args.extend(paths.iter().map(String::as_str));
    // pacman checks the cache's signatures with the new keyring (ADR 0051).
    keyring_wait(m, env, STEPS[6]).map_err(|e| why(&e))?;
    let r = chroot(m, env, STEPS[6], &args);
    let _ = std::fs::remove_file(m.path(&format!("{mnt}{CONF_PATH}")));
    r.map_err(|e| why(&e))?;
    Ok(names)
}

/// The table and the plan this machine gets, or why there is none.
pub type Hardware = Result<(crate::hardware_plan::Table, crate::hardware_plan::Plan), String>;

/// The hardware plan of the machine at `m.root` (the live system: the
/// machine being installed), by the embedded table.
///
/// # Errors
///
/// Says why the embedded table cannot be used (never for a tested build).
pub fn hardware_plan<E: Exec>(m: &Machine<E>, arch: &str) -> Hardware {
    let table = crate::hardware_plan::Table::embedded().map_err(|e| e.to_string())?;
    let facts = crate::hardware_plan::facts(&m.root, arch);
    let plan = crate::hardware_plan::plan_for(&table, &facts);
    Ok((table, plan))
}

/// What the installer shows before the install (ADR 0042 H2a): what this
/// machine will get, and why, row by row.
pub fn hardware_preview<E: Exec>(m: &Machine<E>, env: &Env) -> Vec<String> {
    let arch = env.arch.as_str();
    let image = crate::image::present(m);
    match hardware_plan(m, arch) {
        Ok((t, p)) => {
            let base = packages(m, env).unwrap_or_default();
            // The driver cache as the medium lists it (ADR 0045); the
            // install checks it against the signed manifest before use.
            let cache = image
                .then(|| crate::driver_cache::peek(&m.path(crate::medium::BOOTMNT)))
                .flatten();
            crate::hardware_install::preview(&t, p, arch, image, &base, cache.as_ref()).summary()
        }
        Err(why) => crate::hardware_install::Decision::unavailable(
            arch,
            crate::hardware_install::Source::Pacstrap,
            &why,
        )
        .summary(),
    }
}

/// A unit file of the new system at `root`, installed by a package or by
/// the admin.
fn unit_exists(root: &Path, unit: &str) -> bool {
    simurvan_system::hardware_rows::unit_exists(root, unit)
}

/// Step 6 from the image (ADR 0027 decision 3): the root, `/boot` onto the
/// ESP, the files the live system holds, then what pacstrap would have
/// made for this machine (its mirror list, its own pacman keyring, its
/// machine id).
///
/// ADR 0039: the files the live system holds are copied by threads of
/// their own while tar unpacks the archive beside them (the two write
/// disjoint files: the archive was made without the shared ones), read
/// from a mount of the live root image of their own that decompresses on
/// every processor ([`live_view`]). Either half failing stops the step;
/// nothing is marked installed until step 12 has synced it all.
fn unpack<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    mnt: &str,
    f: &crate::image::Found<'_, E>,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    use crate::image::{BOOT_TAR, ROOT_TAR, ZSTD_LONG};
    use std::sync::atomic::{AtomicBool, Ordering};
    let dir = f.dir();
    let view = live_view(m, env, f);
    let live = view
        .as_ref()
        .map_or_else(|| m.root.clone(), |at| m.path(at));
    let target = m.path(mnt);
    let all: u64 = f.shared.iter().map(|s| s.size).sum();
    let cancel = AtomicBool::new(false);
    let (tx, rx) = std::sync::mpsc::channel::<(String, u64)>();
    let shared: &[crate::image::Shared] = &f.shared;
    let (live, target, cancel) = (&live, &target, &cancel);
    let unpacked = std::thread::scope(|scope| {
        let copying = scope.spawn(move || {
            crate::image::copy_shared_until(
                live,
                target,
                shared,
                &mut |s| {
                    let _ = tx.send((s.path.clone(), s.size));
                },
                cancel,
            )
        });
        // Each file the copy has done moves the bar. tar runs on this
        // thread, since the runner and `progress` need not be shareable
        // with another (`Exec` is not `Sync`), so what the copy reported
        // is handed on at each line tar prints (one per file it unpacks)
        // and the rest once tar is done. Audit IC-11: it was all handed on
        // after tar, and the bar stood still for most of the step.
        let mut sent = 0u64;
        let mut report = |(p, size): (String, u64)| {
            progress(Event::Detail(format!("/{p}")));
            sent += size;
            progress(Event::Progress(sent, all));
        };
        let tars = unpack_archives(m, mnt, &dir, ROOT_TAR, BOOT_TAR, ZSTD_LONG, &mut |_| {
            rx.try_iter().for_each(&mut report);
        });
        if tars.is_err() {
            cancel.store(true, Ordering::Relaxed);
        }
        rx.iter().for_each(&mut report);
        let copied = copying
            .join()
            .unwrap_or_else(|_| Err("a copying thread stopped".into()));
        tars.map(|()| copied)
    });
    if let Some(v) = &view {
        let _ = m.exec.output("umount", &[v]);
    }
    let bytes = unpacked?.map_err(|message| Error::Step {
        step: STEPS[6],
        message: format!("copying from the live system: {message}"),
    })?;
    progress(Event::Note(format!(
        "{} files ({} MiB) copied from the live system and checked",
        f.shared.len(),
        bytes >> 20
    )));
    // The machine's own pacman keyring is made beside the next steps (ADR
    // 0051); every pacman transaction waits for it ([`keyring_wait`]).
    unpack_tail(m, env)
}

/// The root file system, made by the install itself (step 4, or step 7
/// when the block image was not written): btrfs, labelled as the block
/// image is.
fn mkfs_root<E: Exec>(m: &Machine<E>, step: &'static str, dev: &str) -> Result<(), Error> {
    run(
        m,
        step,
        "mkfs.btrfs",
        &["-f", "-L", crate::root_image::FS_LABEL, dev],
    )
    .map(|_| ())
}

/// The subvolumes mounted by name at `mnt`, then the ESP at `mnt/boot`;
/// with `create`, the subvolumes are made first (a file system of the
/// install's own; the block image brings them).
fn mount_root<E: Exec>(
    m: &Machine<E>,
    step: &'static str,
    root: &str,
    esp: &str,
    mnt: &str,
    create: bool,
) -> Result<(), Error> {
    if create {
        run(m, step, "mount", &["-t", "btrfs", root, mnt])?;
        for (sv, _) in SUBVOLUMES {
            run(
                m,
                step,
                "btrfs",
                &["subvolume", "create", &format!("{mnt}/{sv}")],
            )?;
        }
        run(m, step, "umount", &[mnt])?;
    }
    for (sv, at) in SUBVOLUMES {
        let target = format!("{mnt}{}", if at == "/" { "" } else { at });
        if at != "/" {
            run(m, step, "mkdir", &["-p", &target])?;
        }
        run(
            m,
            step,
            "mount",
            &[
                "-t",
                "btrfs",
                "-o",
                &format!("subvol={sv},{INSTALL_COMPRESS},noatime"),
                root,
                &target,
            ],
        )?;
    }
    run(m, step, "mkdir", &["-p", &format!("{mnt}/boot")])?;
    run(
        m,
        step,
        "mount",
        &[
            "-t",
            "vfat",
            "-o",
            "fmask=0077,dmask=0077",
            esp,
            &format!("{mnt}/boot"),
        ],
    )?;
    Ok(())
}

/// Where libblkid keeps what it read of each device: dropped after the
/// block image's UUID changed, so the `blkid` of step 11 reads the device
/// again rather than an entry from before.
const BLKID_CACHE: &str = "/run/blkid/blkid.tab";

/// Step 7 with the block image (ADR 0088): written, made this machine's
/// own and grown ([`write_block`]); `/boot` onto the ESP from its archive;
/// then what each machine makes for itself, as [`unpack`] does. When the
/// block image cannot be written, checked or mounted, the file system is
/// made over whatever was written and the files are copied as before:
/// said in a note, never a stop.
fn install_block_or_files<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    mnt: &str,
    root: &str,
    esp: &str,
    f: &crate::image::Found<'_, E>,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    match write_block(m, mnt, root, esp, f, progress) {
        Ok(note) => {
            target_mounted(m, STEPS[6], mnt, root, esp)?;
            progress(Event::Note(note));
            let dir = f.dir();
            unpack_boot(
                m,
                mnt,
                &dir,
                crate::image::BOOT_TAR,
                crate::image::ZSTD_LONG,
            )?;
            unpack_tail(m, env)
        }
        Err(why) => {
            progress(Event::Note(format!(
                "the block image is not used ({why}): the files are copied instead"
            )));
            // Whatever of it is mounted goes; the file system is made anew.
            let _ = m.exec.output("umount", &["-R", mnt]);
            mkfs_root(m, STEPS[6], root)?;
            mount_root(m, STEPS[6], root, esp, mnt, true)?;
            target_mounted(m, STEPS[6], mnt, root, esp)?;
            unpack(m, env, mnt, f, progress)
        }
    }
}

/// The block image onto `root` (ADR 0088): planned, written in one stream
/// with one sync and the bytes written held to the medium's signed
/// manifest (ADR 0097), given its own UUID (`btrfstune -M`, checked in the superblock and
/// in udev's database, which genfstab reads), mounted as the install
/// mounts its subvolumes, grown to the partition, its single metadata
/// made DUP (ADR 0090). The note to give, or why not, for the fallback.
fn write_block<E: Exec>(
    m: &Machine<E>,
    mnt: &str,
    root: &str,
    esp: &str,
    f: &crate::image::Found<'_, E>,
    progress: &mut dyn FnMut(Event),
) -> Result<String, String> {
    use crate::block_image as bi;
    let (image, sha) = f
        .block
        .as_ref()
        .ok_or_else(|| bi::Refusal::Missing.to_string())?;
    let size = std::fs::metadata(image)
        .map_err(|e| format!("{}: {e}", image.display()))?
        .len();
    let sb = bi::Super::read(image)?;
    let dev = m.path(root);
    let plan =
        bi::plan(image, size, &sb, *sha, bi::device_size(&dev)?).map_err(|r| r.to_string())?;
    let mib = size >> 20;
    // One read (ADR 0097, audit IC-3): the bytes written are the ones held
    // to the medium's manifest, after the sync; not as built, the copy is
    // zeroed and the files are copied instead.
    progress(Event::Detail(format!(
        "$ simurvan-installer: write {} to {root} ({mib} MiB, {} MiB writes, one sync), sha256 of what is written against the medium's manifest",
        image.display(),
        bi::CHUNK >> 20
    )));
    let began = std::time::Instant::now();
    bi::write(&plan, &dev, &mut |d, t| progress(Event::Progress(d, t)))?;
    let took = began.elapsed();
    let new = bi::new_uuid()?;
    let after = bi::after_write(root, mnt, &new);
    let step = STEPS[6];
    // udev reads the written device first (its watch sees the close), so
    // its probe never races btrfstune's write of the superblock.
    let _ = m.exec.output("udevadm", &["settle"]);
    for c in &after.before_mount {
        let args: Vec<&str> = c.args.iter().map(String::as_str).collect();
        run(m, step, c.program, &args).map_err(|e| why(&e))?;
    }
    bi::check_own(&dev, &plan, &new)?;
    let want = bi::uuid_text(&new);
    // udev reads the new UUID (genfstab and /dev/disk/by-uuid use it), and
    // libblkid's cache forgets the old one.
    let _ = m
        .exec
        .output("udevadm", &["trigger", "--settle", "--action=change", root]);
    let _ = std::fs::remove_file(m.path(BLKID_CACHE));
    let seen = run(m, step, "lsblk", &["-d", "-n", "-o", "UUID", root]).map_err(|e| why(&e))?;
    if seen.trim() != want {
        return Err(format!(
            "udev gives {root} the UUID \"{}\", not the new {want}",
            seen.trim()
        ));
    }
    mount_root(m, step, root, esp, mnt, false).map_err(|e| why(&e))?;
    for c in &after.after_mount {
        let args: Vec<&str> = c.args.iter().map(String::as_str).collect();
        run(m, step, c.program, &args).map_err(|e| why(&e))?;
    }
    Ok(format!(
        "the block image is written: {mib} MiB in {:.1} s, checked against the manifest, its own file system UUID {want}, grown to {} MiB, its metadata made DUP",
        took.as_secs_f64(),
        plan.device_size >> 20
    ))
}

/// What each machine makes for itself once its root is there, from the
/// image's files or its block image: its mirror list, its own pacman
/// keyring (beside the next steps, ADR 0051), its machine id.
fn unpack_tail<E: Exec>(m: &Machine<E>, env: &Env) -> Result<(), Error> {
    let ml =
        std::fs::read_to_string(m.path("/etc/pacman.d/mirrorlist")).map_err(|e| Error::Step {
            step: STEPS[6],
            message: format!("/etc/pacman.d/mirrorlist: {e}"),
        })?;
    write(m, env, STEPS[6], "/etc/pacman.d/mirrorlist", &ml)?;
    keyring_start(m, env)?;
    chroot(m, env, STEPS[6], &["systemd-machine-id-setup"])?;
    Ok(())
}

/// The new system's pacman keyring, from the live system's `pacman-key`
/// (the same snapshot's) with `--gpgdir` in the new system and its own
/// keyrings (`--populate-from`): ADR 0051. It runs in the background while
/// steps 7 to 9 go on (the boot images, mostly), so its 4 to 10 s are no
/// longer added to the install. Its output goes to [`KEYRING_LOG`], its
/// exit code to [`KEYRING_STATUS`] once it has ended and gpg's agents of
/// that directory are stopped; [`keyring_wait`] reads both.
const KEYRING_START: &str = r#"g="$1/etc/pacman.d/gnupg"
rm -f -- "$3" "$3.tmp"
{
    pacman-key --gpgdir "$g" --init &&
        pacman-key --gpgdir "$g" --populate-from "$1/usr/share/pacman/keyrings" --populate
    s=$?
    gpgconf --homedir "$g" --kill all
    echo "$s" >"$3.tmp" && mv -f -- "$3.tmp" "$3"
} >"$2" 2>&1 </dev/null &
"#;

/// Waits for [`KEYRING_START`]'s job: its exit code, its output on failure
/// (as standard error, so the step's message carries it), or a stop after
/// `$3` tenths of a second.
const KEYRING_WAIT: &str = r#"i=0
while [[ ! -s $1 ]]; do
    if (( i++ >= $3 )); then
        cat -- "$2" >&2
        echo "the pacman keyring was not made in $(($3 / 10)) s" >&2
        exit 1
    fi
    sleep 0.1
done
s=$(<"$1")
if [[ $s != 0 ]]; then
    cat -- "$2" >&2
    echo "pacman-key ended with $s" >&2
    exit 1
fi
"#;

/// [`KEYRING_START`]'s output and exit code, in the installer's scratch
/// space.
const KEYRING_LOG: &str = "keyring.log";
const KEYRING_STATUS: &str = "keyring.status";

/// The longest [`keyring_wait`] waits, in tenths of a second: the keyring
/// takes 4 to 10 s on CI's two processors (ADR 0039); ten minutes is a
/// machine that has stopped, not a slow one.
const KEYRING_WAIT_TENTHS: u32 = 6000;

fn keyring_start<E: Exec>(m: &Machine<E>, env: &Env) -> Result<(), Error> {
    let work = env.work.to_string_lossy();
    run(
        m,
        STEPS[6],
        "bash",
        &[
            "-c",
            KEYRING_START,
            "simurvan-keyring",
            &env.mnt,
            &format!("{work}/{KEYRING_LOG}"),
            &format!("{work}/{KEYRING_STATUS}"),
        ],
    )
    .map(|_| ())
}

/// Waits for the keyring [`keyring_start`] began: before every pacman
/// transaction in the new system and at the latest after the boot images
/// (ADR 0051). Again once it has ended, it returns at once.
fn keyring_wait<E: Exec>(m: &Machine<E>, env: &Env, step: &'static str) -> Result<(), Error> {
    let work = env.work.to_string_lossy();
    run(
        m,
        step,
        "bash",
        &[
            "-c",
            KEYRING_WAIT,
            "simurvan-keyring-wait",
            &format!("{work}/{KEYRING_STATUS}"),
            &format!("{work}/{KEYRING_LOG}"),
            &KEYRING_WAIT_TENTHS.to_string(),
        ],
    )
    .map(|_| ())
}

/// Stops a keyring job an install left running (it stopped, or an earlier
/// run of the installer did): the job itself, its `pacman-key` and every
/// gpg process of the new system's keyring directory (`gpg`, `gpg-agent`,
/// `gpgconf`...; audit IL-03: the agent was missed and kept files under
/// the mount point open). Nothing else.
fn keyring_stop<E: Exec>(m: &Machine<E>, mnt: &str) {
    for pattern in [
        format!("simurvan-keyring {mnt} "),
        format!("pacman-key --gpgdir {mnt}/etc/pacman.d/gnupg"),
        format!("gpg[a-z-]* .*--homedir {mnt}/etc/pacman.d/gnupg"),
    ] {
        let _ = m.exec.output("pkill", &["-f", &pattern]);
    }
}

/// The image's two archives: the root, then `/boot` onto the ESP. `line`
/// gets each line tar prints while it unpacks the root (`-v`: one per
/// file), as it prints it.
fn unpack_archives<E: Exec>(
    m: &Machine<E>,
    mnt: &str,
    dir: &Path,
    root_tar: &str,
    boot_tar: &str,
    long: &str,
    line: &mut dyn FnMut(&str),
) -> Result<(), Error> {
    let root_cmd = format!(
        "zstd -dc {long} -- \"$1\" | tar -xvpf - --xattrs --xattrs-include='*' --acls --numeric-owner -C \"$2\""
    );
    m.exec
        .stream(
            "bash",
            &[
                "-o",
                "pipefail",
                "-c",
                &root_cmd,
                "simurvan-image",
                &dir.join(root_tar).to_string_lossy(),
                mnt,
            ],
            line,
        )
        .map_err(step_err(STEPS[6]))?;
    unpack_boot(m, mnt, dir, boot_tar, long)
}

/// The image's `/boot` archive onto the ESP mounted at `mnt/boot`.
fn unpack_boot<E: Exec>(
    m: &Machine<E>,
    mnt: &str,
    dir: &Path,
    boot_tar: &str,
    long: &str,
) -> Result<(), Error> {
    // FAT keeps no owners or modes: the ESP's own mount options decide.
    let esp_cmd = format!(
        "zstd -dc {long} -- \"$1\" | tar -xvf - --no-same-owner --no-same-permissions -C \"$2\""
    );
    run(
        m,
        STEPS[6],
        "bash",
        &[
            "-o",
            "pipefail",
            "-c",
            &esp_cmd,
            "simurvan-image",
            &dir.join(boot_tar).to_string_lossy(),
            &format!("{mnt}/boot"),
        ],
    )?;
    Ok(())
}

/// Where the shared files are read from (ADR 0039): the live root image
/// mounted once more, read-only, with one decompressor per processor
/// (squashfs `threads=percpu`; archiso's own mount of it decompresses on
/// one). `None` when that mount cannot be made (an older kernel, no loop
/// device): the files are then read from the live root, as before. Either
/// way every file is checked against its SHA-256 as it is copied. The
/// mount point, as the live system names it.
///
/// ADR 0089: when the live root stands on the block image
/// ([`crate::medium::live_layer`]), the live root image is only the live
/// system's layer and lacks the shared files, which the image under it
/// holds: they are read from the live root.
fn live_view<E: Exec>(m: &Machine<E>, env: &Env, f: &crate::image::Found<'_, E>) -> Option<String> {
    if f.medium_root()
        .join(crate::medium::live_layer(m.arch))
        .is_file()
    {
        return None;
    }
    let image = f.root_image(m);
    if !image.is_file() {
        return None;
    }
    let at = live_view_dir(env);
    // A view an interrupted run left behind is not reused.
    let _ = m.exec.output("umount", &[&at]);
    std::fs::create_dir_all(m.path(&at)).ok()?;
    m.exec
        .output(
            "mount",
            &[
                "-t",
                "squashfs",
                "-o",
                "ro,loop,threads=percpu",
                &image.to_string_lossy(),
                &at,
            ],
        )
        .ok()?;
    let fs = m
        .exec
        .output("findmnt", &["-n", "-o", "FSTYPE", "--mountpoint", &at])
        .unwrap_or_default();
    if fs.trim() == "squashfs" {
        Some(at)
    } else {
        let _ = m.exec.output("umount", &[&at]);
        None
    }
}

/// Where [`live_view`] mounts the live root image: the installer's scratch
/// space, never under the new system.
fn live_view_dir(env: &Env) -> String {
    format!("{}/live-root", env.work.to_string_lossy())
}

/// How long, once udev's whole queue did not empty, the install waits for
/// the disk's own devices (seconds). Their events were queued with the
/// rest a settle timeout ago, so by then they are done unless the disk
/// itself hangs.
const DEVICE_WAIT: &str = "--timeout=60";

/// udev has read what a step just changed on the disk, so `lsblk` and
/// `/dev/disk/by-*` show it. `udevadm settle` waits for udev's whole queue,
/// and one driver whose probe hangs keeps that queue from emptying for
/// minutes: on a T2 Mac the stock kernel's applesmc probes the SMC's
/// legacy I/O ports, which the T2 no longer answers (`applesmc
/// applesmc.768: probe with driver applesmc failed with error -5` a minute
/// after boot, the module's load failing a minute later), and the
/// partition step stopped on `Timed out while waiting for udev queue to
/// empty` (ADR 0068's hardware harness, `apple-macbookpro16-1`). A worker
/// stuck on another device never holds up this disk's events, so a settle
/// that fails falls back to `udevadm wait` for the disk's own devices
/// (`devices`, asked only then): initialized in udev's database, or the
/// step stops as before, naming both. Returns whether it fell back.
fn settle<E: Exec>(
    m: &Machine<E>,
    step: &'static str,
    devices: &dyn Fn() -> Result<Vec<String>, Error>,
    progress: &mut dyn FnMut(Event),
) -> Result<bool, Error> {
    let Err(busy) = run(m, step, "udevadm", &["settle"]) else {
        return Ok(false);
    };
    let busy = why(&busy);
    let devices = devices()?;
    let mut args = vec!["wait", DEVICE_WAIT];
    args.extend(devices.iter().map(String::as_str));
    run(m, step, "udevadm", &args).map_err(|e| Error::Step {
        step,
        message: format!(
            "udev's queue did not empty ({busy}), and {} did not become ready either: {}",
            devices.join(" "),
            why(&e)
        ),
    })?;
    progress(Event::Note(format!(
        "udev's queue did not empty ({busy}); this disk's own devices are ready ({}), so the install goes on",
        devices.join(", ")
    )));
    Ok(true)
}

/// Every device file of `disk`, the disk first: what [`settle`] waits for
/// after its table changed.
fn disk_devices<E: Exec>(
    m: &Machine<E>,
    step: &'static str,
    disk: &str,
) -> Result<Vec<String>, Error> {
    let out = run(m, step, "lsblk", &["-n", "-l", "-p", "-o", "PATH", disk])?;
    let mut devices: Vec<String> = out
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .map(str::to_owned)
        .collect();
    if devices.is_empty() {
        devices.push(disk.to_owned());
    }
    Ok(devices)
}

/// The two partitions of `disk`, in order, once the kernel has read the new
/// table.
fn partitions<E: Exec>(m: &Machine<E>, disk: &str) -> Result<(String, String), Error> {
    let out = run(
        m,
        STEPS[2],
        "lsblk",
        &["-n", "-l", "-p", "-o", "PATH,TYPE", disk],
    )?;
    let parts: Vec<String> = out
        .lines()
        .filter_map(|l| {
            let mut w = l.split_whitespace();
            match (w.next(), w.next()) {
                (Some(p), Some("part")) => Some(p.to_owned()),
                _ => None,
            }
        })
        .collect();
    match parts.as_slice() {
        [esp, root] => Ok((esp.clone(), root.clone())),
        _ => Err(Error::Step {
            step: STEPS[2],
            message: format!(
                "{disk} should have 2 partitions now, it has {}",
                parts.len()
            ),
        }),
    }
}

/// The partitions step 1 of a free-space install removes, decided from the
/// table as it is now, never from the numbers the plan was made with (audit
/// IC-2): every partition that still carries an unfinished Simurvan name
/// (ADR 0054) and lies wholly inside the plan's gap. A number that changed
/// hands since the plan (another tool, a second installer on another
/// console) or a leftover in another gap is left alone. A run that failed
/// after step 2 left its two there and *Run again* reuses the same plan, so
/// they are found here too (audit IH-01); a run that failed between the
/// delete and step 2 finds nothing left to delete.
///
/// # Errors
///
/// When the table cannot be read: nothing is deleted on a guess.
fn free_space_leftovers<E: Exec>(
    m: &Machine<E>,
    disk: &str,
    gap: &crate::disks::Gap,
) -> Result<Vec<u32>, Error> {
    let json = run(m, STEPS[1], "sfdisk", &["--json", disk])?;
    let now = crate::disks::parse_table(&json, disk).map_err(|e| Error::Step {
        step: STEPS[1],
        message: format!("{disk}'s partition table cannot be read, so nothing is removed: {e}"),
    })?;
    Ok(now
        .reclaim_at
        .iter()
        .filter(|(_, first, last)| *first >= gap.start && *last <= gap.end)
        .map(|(n, _, _)| *n)
        .collect())
}

/// The two partitions a free-space install just made: partition numbers
/// `esp` and `root` of `disk`, each still carrying its unfinished name
/// (ADR 0054), or the install stops before formatting anything.
///
/// `lsblk -P` prints `KEY="value"` pairs, so a column that is empty or
/// padded (`-l` pads PATH on disks with ten or more partitions) cannot
/// shift the others.
fn named_partitions<E: Exec>(
    m: &Machine<E>,
    disk: &str,
    esp: u32,
    root: u32,
) -> Result<(String, String), Error> {
    let out = run(
        m,
        STEPS[2],
        "lsblk",
        &["-n", "-P", "-p", "-o", "PATH,TYPE,PARTN,PARTLABEL", disk],
    )?;
    let rows: Vec<Vec<(String, String)>> = out.lines().map(lsblk_pairs).collect();
    let field = |row: &[(String, String)], k: &str| {
        row.iter()
            .find(|(key, _)| key == k)
            .map(|(_, v)| v.clone())
            .unwrap_or_default()
    };
    let find = |n: u32, name: &str| -> Result<String, Error> {
        let hits: Vec<&Vec<(String, String)>> = rows
            .iter()
            .filter(|r| field(r, "TYPE") == "part" && field(r, "PARTN") == n.to_string())
            .collect();
        match hits.as_slice() {
            [r] if field(r, "PARTLABEL") == name && !field(r, "PATH").is_empty() => {
                Ok(field(r, "PATH"))
            }
            [r] => Err(Error::Step {
                step: STEPS[2],
                message: format!(
                    "partition {n} of {disk} is named `{}`, not `{name}`; nothing is formatted",
                    field(r, "PARTLABEL")
                ),
            }),
            _ => Err(Error::Step {
                step: STEPS[2],
                message: format!(
                    "{disk} should have one partition {n} named `{name}` now, it has {}; nothing is formatted",
                    hits.len()
                ),
            }),
        }
    };
    Ok((
        find(esp, ESP_NAME_UNFINISHED)?,
        find(root, ROOT_NAME_UNFINISHED)?,
    ))
}

/// One line of `lsblk -P`: its `KEY="value"` pairs in order. lsblk writes
/// a `"` or `\` inside a value as `\x22` or `\x5c`, so a value ends at the
/// next `"`; those escapes are decoded.
fn lsblk_pairs(line: &str) -> Vec<(String, String)> {
    let mut pairs = Vec::new();
    let mut rest = line.trim_start();
    while let Some((key, after)) = rest.split_once("=\"") {
        let Some((value, tail)) = after.split_once('"') else {
            break;
        };
        pairs.push((key.trim().to_owned(), unescape_lsblk(value)));
        rest = tail.trim_start();
    }
    pairs
}

/// lsblk's `\xHH` escapes, as bytes; anything else as it is.
fn unescape_lsblk(v: &str) -> String {
    let b = v.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        let escaped = b
            .get(i..i + 2)
            .filter(|p| *p == b"\\x")
            .and_then(|_| b.get(i + 2..i + 4))
            .and_then(|h| std::str::from_utf8(h).ok())
            .and_then(|h| u8::from_str_radix(h, 16).ok());
        if let Some(byte) = escaped {
            out.push(byte);
            i += 4;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Stops the LVM volumes, RAID arrays and unlocked LUKS containers built on
/// `disk`, innermost first, as the erase the person confirmed needs (the
/// *Where* screen named them; a holder shared with another disk was refused
/// there). Fails when one is still active afterwards.
fn stop_holders<E: Exec>(m: &Machine<E>, disk: &str) -> Result<(), Error> {
    let list = run(
        m,
        STEPS[1],
        "lsblk",
        &["-l", "-n", "-p", "-o", "TYPE,PATH", disk],
    )?;
    // lsblk lists parents before children: stop from the end.
    let mut seen: Vec<(String, String)> = Vec::new();
    for l in list.lines() {
        let mut w = l.split_whitespace();
        if let (Some(k), Some(p)) = (w.next(), w.next())
            && crate::disks::is_holder(k)
            && !seen.iter().any(|(q, _)| q == p)
        {
            seen.push((p.to_owned(), k.to_owned()));
        }
    }
    for (p, k) in seen.iter().rev() {
        let r = if crate::disks::is_md(k) {
            m.exec.output("mdadm", &["--stop", p])
        } else if k == "crypt" {
            m.exec.output("cryptsetup", &["close", p])
        } else {
            m.exec.output("dmsetup", &["remove", "--retry", p])
        };
        if let Err(e) = r {
            return Err(Error::Step {
                step: STEPS[1],
                message: format!("could not stop {p} ({k}) on {disk}: {e}"),
            });
        }
    }
    let after = run(
        m,
        STEPS[1],
        "lsblk",
        &["-l", "-n", "-p", "-o", "TYPE,PATH", disk],
    )?;
    if let Some(l) = after.lines().find(|l| {
        l.split_whitespace()
            .next()
            .is_some_and(crate::disks::is_holder)
    }) {
        return Err(Error::Step {
            step: STEPS[1],
            message: format!("still active on {disk}: {}", l.trim()),
        });
    }
    Ok(())
}

/// Where the live system's iwd keeps the networks joined on it.
pub const IWD_DIR: &str = "/var/lib/iwd";

/// The networks iwd knows in `dir` as `NetworkManager` keyfiles: (file name,
/// contents). WPA-PSK (`.psk`, a passphrase or the 64-hex key) and open
/// (`.open`) networks; a name iwd wrote as `=hex` is decoded, and one that
/// is not UTF-8 or would not make a file name is left out, as are
/// enterprise (`.8021x`) networks. A network iwd knows twice is one
/// profile, the secured one when there is one.
pub fn wifi_profiles(dir: &Path) -> Vec<(String, String)> {
    let Ok(rd) = std::fs::read_dir(dir) else {
        return Vec::new();
    };
    let mut files: Vec<_> = rd.flatten().map(|e| e.path()).collect();
    files.sort();
    let found = files.iter().filter_map(|p| {
            let ext = p.extension()?.to_str()?;
            let stem = p.file_stem()?.to_str()?;
            let ssid = match stem.strip_prefix('=') {
                Some(hex) => {
                    let bytes: Option<Vec<u8>> = (0..hex.len())
                        .step_by(2)
                        .map(|i| u8::from_str_radix(hex.get(i..i + 2)?, 16).ok())
                        .collect();
                    String::from_utf8(bytes?).ok()?
                }
                None => stem.to_owned(),
            };
            if ssid.is_empty() || ssid.contains(['/', '\n', '\r', '\0']) || ssid.starts_with('.') {
                return None;
            }
            let text = std::fs::read_to_string(p).ok()?;
            // A value as iwd reads it: blanks after `=` dropped, trailing
            // ones kept (a passphrase may end in a space).
            let get = |k: &str| {
                text.lines().find_map(|l| {
                    let (key, v) = l.trim_start().split_once('=')?;
                    (key.trim_end() == k).then(|| v.trim_start_matches([' ', '\t']).to_owned())
                })
            };
            let hidden = get("Hidden").as_deref().map(str::trim) == Some("true");
            let psk = ext == "psk";
            let security = match ext {
                "psk" => {
                    // The passphrase in iwd's escaping (audit IM-06),
                    // else the 64-hex key; one iwd could not read is left
                    // out.
                    let psk = match get("Passphrase") {
                        Some(v) => crate::wifi::unescape_value(&v)?,
                        None => get("PreSharedKey")?.trim().to_owned(),
                    };
                    if psk.is_empty() || psk.contains(['\n', '\r']) {
                        return None;
                    }
                    format!(
                        "\n[wifi-security]\nkey-mgmt=wpa-psk\npsk={}\n",
                        crate::wifi::escape_value(&psk)
                    )
                }
                "open" => String::new(),
                _ => return None,
            };
            let uuid = std::fs::read_to_string("/proc/sys/kernel/random/uuid")
                .map(|u| u.trim().to_owned())
                .unwrap_or_default();
            let uuid_line = if uuid.is_empty() {
                String::new()
            } else {
                format!("uuid={uuid}\n")
            };
            Some((
                format!("{ssid}.nmconnection"),
                format!(
                    "[connection]\nid={}\n{uuid_line}type=wifi\n\n[wifi]\nmode=infrastructure\nssid={}\n{}{security}\n[ipv4]\nmethod=auto\n\n[ipv6]\nmethod=auto\n",
                    crate::wifi::escape_value(&ssid),
                    keyfile_ssid(&ssid),
                    if hidden { "hidden=true\n" } else { "" }
                ),
                psk,
            ))
        });
    // One profile per network (audit RX-IN-11): iwd can know a name twice
    // (`Home.open` and `Home.psk`, or `=hex` and plain), and both would be
    // the same keyfile, the one written last winning. The secured one is
    // kept.
    let mut out: Vec<(String, String, bool)> = Vec::new();
    for (name, text, psk) in found {
        match out.iter_mut().find(|(n, _, _)| *n == name) {
            Some(kept) if psk && !kept.2 => *kept = (name, text, psk),
            Some(_) => {}
            None => out.push((name, text, psk)),
        }
    }
    out.into_iter()
        .map(|(name, text, _)| (name, text))
        .collect()
}

/// A network name as `NetworkManager`'s keyfile `ssid=` reads it back
/// unchanged (audit IL-05): as it is when it is plain text, else as its
/// bytes (`92;32;97;`), the keyfile's other form for an SSID. Not plain: a
/// `\` or a control character (`GKeyFile` unescapes them), `;` (it marks
/// the byte form), a blank at either end (dropped), or digits alone (read
/// as the byte form).
fn keyfile_ssid(ssid: &str) -> String {
    let plain = !ssid.is_empty()
        && !ssid.starts_with(' ')
        && !ssid.ends_with(' ')
        && !ssid
            .chars()
            .any(|c| c == '\\' || c == ';' || c.is_control())
        && !ssid.chars().all(|c| c.is_ascii_digit());
    if plain {
        ssid.to_owned()
    } else {
        ssid.bytes().fold(String::new(), |mut out, b| {
            out.push_str(&b.to_string());
            out.push(';');
            out
        })
    }
}

/// Let go of what an earlier, interrupted run of the installer left in its
/// own mount point: the gpg-agent pacstrap started for the new keyring, and
/// the mounts under [`Env::mnt`] (lazily when a process still holds one).
/// Run before the disks are read, so the disk of that run is offered again,
/// and only while holding the installer lock ([`crate::instance::claim`]):
/// run beside a working installer, it would end that install.
/// Touches nothing outside the installer's mount point.
pub fn release_previous<E: Exec>(m: &Machine<E>, env: &Env) {
    let mnt = env.mnt.as_str();
    // Its keyring job (ADR 0051), before the agent it started.
    keyring_stop(m, mnt);
    let _ = m.exec.output(
        "pkill",
        &[
            "-f",
            &format!("gpg-agent.*--homedir {mnt}/etc/pacman.d/gnupg"),
        ],
    );
    // An earlier run's image unpacking (ADR 0027): its tar still writes
    // into the mount point; zstd then ends on the broken pipe.
    let _ = m
        .exec
        .output("pkill", &["-f", &format!("^tar -x.* -C {mnt}")]);
    if m.exec.output("umount", &["-R", mnt]).is_err() {
        let _ = m.exec.output("umount", &["-R", "-l", mnt]);
    }
    // Its own view of the live root image (ADR 0039).
    let _ = m.exec.output("umount", &["-l", &live_view_dir(env)]);
    // The encrypted root an interrupted run opened (ADR 0024).
    if m.path(&format!("/dev/mapper/{MAPPER}")).exists() {
        let _ = m.exec.output("cryptsetup", &["close", MAPPER]);
    }
}

/// The live system's own shutdown ramfs list (mkinitcpio's tmpfiles entry).
const LIVE_SHUTDOWN_CONF: &str = "/run/initramfs/mkinitcpio-shutdown.conf";

/// Runs `f` and then puts the live system's shutdown ramfs list back as it
/// was, whatever `f` returned.
///
/// pacstrap and arch-chroot bind the live system's `/run` into the new
/// system, so a package's tmpfiles entry installed there (plymouth's
/// `HOOKS+=(plymouth-shutdown)`) lands in the live system's list. The live
/// ISO has no such hook, and its poweroff after the install then failed
/// with "Hook 'plymouth-shutdown' cannot be found".
fn keeping_live_shutdown_conf<E: Exec, T>(m: &Machine<E>, f: impl FnOnce() -> T) -> T {
    let p = m.path(LIVE_SHUTDOWN_CONF);
    let before = std::fs::read(&p).ok();
    let r = f();
    let changed = before
        .as_deref()
        .is_some_and(|b| std::fs::read(&p).ok().as_deref() != Some(b));
    if let (true, Some(b)) = (changed, before) {
        // Best effort: the install's own result is what the user needs.
        let _ = std::fs::write(&p, b);
    }
    r
}

/// The runner the steps use during an install: the machine's own, and each
/// command, then each line it prints, as an [`Event::Detail`]. A password's
/// hash never shows: `openssl`'s output is not shown, and an argument that
/// is a crypt hash, or follows `-p`, is masked.
struct Shown<'a, E: Exec> {
    inner: &'a E,
    emit: &'a dyn Fn(Event),
}

/// The details view's line for a command about to run. `-p` is a password
/// only to `useradd` and `usermod` (run directly or in the chroot); to
/// `mkdir`, `lsblk` and the rest it is not, and what follows it is shown.
fn command_line(program: &str, args: &[&str]) -> String {
    let mut line = format!("$ {program}");
    let takes_password = std::iter::once(program)
        .chain(args.iter().copied())
        .any(|a| a == "useradd" || a == "usermod");
    let mut mask = false;
    for a in args {
        line.push(' ');
        if mask || a.starts_with("$6$") || a.starts_with("$y$") {
            line.push_str("\u{2022}\u{2022}\u{2022}");
        } else {
            line.push_str(a);
        }
        mask = takes_password && (*a == "-p" || *a == "--password");
    }
    line
}

/// Whether a line a command printed may be shown.
fn showable(program: &str, line: &str) -> bool {
    program != "openssl" && !line.trim().is_empty() && !line.contains("$6$")
}

impl<E: Exec> Exec for Shown<'_, E> {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
        self.stream(program, args, &mut |_| {})
    }

    fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
        (self.emit)(Event::Detail(command_line(program, args)));
        self.inner.live(program, args)
    }

    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, simurvan_system::Error> {
        (self.emit)(Event::Detail(command_line(program, args)));
        self.inner.stream(program, args, &mut |l| {
            if showable(program, l) {
                (self.emit)(Event::Detail(l.to_owned()));
            }
            line(l);
        })
    }

    /// The command line is shown as for any other; the input never is,
    /// and the program's output is shown as [`showable`] allows.
    fn output_with_input(
        &self,
        program: &str,
        args: &[&str],
        input: &[u8],
    ) -> Result<String, simurvan_system::Error> {
        (self.emit)(Event::Detail(command_line(program, args)));
        let out = self.inner.output_with_input(program, args, input)?;
        for l in out.lines().filter(|l| showable(program, l)) {
            (self.emit)(Event::Detail(l.to_owned()));
        }
        Ok(out)
    }
}

/// What follows a disk that is no longer the one confirmed (audit IC-1).
pub const NOT_THE_DISK: &str =
    "Nothing was written to any disk: start the installer again and choose the disk.";

/// Run the whole install. `progress` gets each step's start and end.
///
/// # Errors
///
/// Stops at the first failing step and names it. The disk is then in no
/// state to boot: run the install again (the first step erases it).
pub fn install<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    c: &Confirmed,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    // ADR 0027 decision 2: every event goes through the journal, which
    // checks the order and writes it for the person, the new system and a
    // test VM's virtio-serial port.
    let mut journal = Journal::live(&m.root);
    // ADR 0025: nothing is written to a disk from a medium whose check
    // has not passed (checked here too, whatever the interface did).
    let medium = crate::medium::current(m);
    if !medium.allows_install() {
        journal.record(&Record::Refused(medium.summary()));
        return Err(Error::Preflight(medium.summary()));
    }
    // ADR 0025 decision 3: a *stop* in the hardware report the interface
    // showed (legacy BIOS, Secure Boot on, too little memory, this disk
    // failing) holds here too.
    let hardware = crate::hardware::current(m);
    if let Some(why) = hardware
        .as_ref()
        .and_then(|r| r.stops_install_to(&c.plan().disk.path))
    {
        journal.record(&Record::Refused(why.clone()));
        return Err(Error::Preflight(why));
    }
    // The keyboard must exist on the login screen too (step 8 writes it
    // there): checked against the live system's table, the same systemd
    // as the new one, before anything is written.
    let table = match std::fs::read_to_string(m.path(regions::KBD_MODEL_MAP)) {
        Ok(t) => t,
        Err(e) => {
            // Said as it is (audit IL-12), not blamed on the keyboard.
            let why = format!(
                "{} cannot be read ({e}), so no keyboard can be checked",
                regions::KBD_MODEL_MAP
            );
            journal.record(&Record::Refused(why.clone()));
            return Err(Error::Preflight(why));
        }
    };
    let keymap = &c.plan().answers.keymap;
    if regions::xkb_for(&table, keymap).is_none() {
        let why = format!(
            "keyboard {keymap}: no graphical layout for it in {}",
            regions::KBD_MODEL_MAP
        );
        journal.record(&Record::Refused(why.clone()));
        return Err(Error::Preflight(why));
    }
    // ADR 0042 H2a: what this machine's hardware needs, read from the live
    // system (the machine being installed) before anything is written. A
    // table or machine that cannot be read costs the hardware part only.
    let hw = hardware_plan(m, &env.arch);
    let journal = std::cell::RefCell::new(journal);
    let out = std::cell::RefCell::new(progress);
    let emit = |event: Event| {
        journal.borrow_mut().record(&Record::Step(event.clone()));
        (out.borrow_mut())(event);
    };
    // Every command the steps run also shows what it does, line by line
    // (the installer's details view).
    let shown = Machine {
        root: m.root.clone(),
        exec: Shown {
            inner: &m.exec,
            emit: &emit,
        },
        arch: m.arch,
    };
    let result = keeping_live_shutdown_conf(m, || {
        install_steps(
            &shown,
            env,
            c,
            &medium,
            hardware.as_ref(),
            &hw,
            &mut |event| {
                emit(event);
            },
        )
    });
    let mut journal = journal.into_inner();
    match &result {
        Ok(()) => {
            journal.record(&Record::Installed);
            keep_journal(m, env, &journal);
        }
        Err(why) => {
            // A keyring still being made (ADR 0051) stops with the install,
            // so nothing holds the new system's files.
            keyring_stop(m, &env.mnt);
            let at = match journal.state() {
                State::Running(i) => Some(i),
                _ => None,
            };
            journal.record(&Record::Failed(at, why.to_string()));
            // Kept when the new system's /var/log is there, so the
            // installed (or half-installed) disk says how far it got.
            keep_journal(m, env, &journal);
        }
    }
    result
}

/// Copy the journal into the new system (ADR 0027 decision 2), when its
/// `/var/log/simurvan` can be made: a failure here never fails the install.
fn keep_journal<E: Exec>(m: &Machine<E>, env: &Env, journal: &Journal) {
    let Some(from) = journal.file() else { return };
    let to = m.path(&env.mnt).join(crate::events::TARGET_JOURNAL);
    // Only into a mounted new system: /mnt/var must already exist.
    if !m.path(&env.mnt).join("var").is_dir() {
        return;
    }
    if let Some(d) = to.parent() {
        let _ = std::fs::create_dir_all(d);
    }
    let _ = std::fs::copy(from, &to);
}

#[allow(
    clippy::too_many_lines,
    clippy::many_single_char_names,
    reason = "the install reads top to bottom, one step after another"
)]
fn install_steps<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    c: &Confirmed,
    medium: &crate::medium::Verdict,
    hardware: Option<&crate::hardware::Report>,
    hw: &Hardware,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    use crate::hardware_install::{self as hwi, Decision, Source};
    let plan = c.plan();
    let arch = env.arch.as_str();
    let a = &plan.answers;
    let disk = plan.disk.path.as_str();
    let mnt = env.mnt.as_str();
    let work = m.path(&env.work.to_string_lossy());
    crate::secret::private_dir(&work).map_err(|message| Error::Step {
        step: STEPS[0],
        message,
    })?;
    let mut step = 0;
    let mut begin = |i: usize, progress: &mut dyn FnMut(Event)| {
        if i > 0 {
            progress(Event::Done(i - 1));
        }
        progress(Event::Start(i, STEPS[i]));
        step = i;
    };

    // 0. The snapshot's servers, from the simurvan-snapshot package on the ISO.
    begin(0, progress);
    // A recovery key shown at the end belongs to this install only.
    let _ = std::fs::remove_file(m.path(RECOVERY_KEY));
    let snap = iso_pkg(m, env, STEPS[0], "simurvan-snapshot-")?;
    let list = run(
        m,
        STEPS[0],
        "bsdtar",
        &[
            "-xOf",
            &snap.to_string_lossy(),
            "etc/pacman.d/simurvan-archive",
        ],
    )?;
    if !list.lines().any(|l| l.starts_with("Server = https://")) {
        return Err(Error::Step {
            step: STEPS[0],
            message: "the snapshot server list names no server".into(),
        });
    }
    let ml = m.path("/etc/pacman.d/mirrorlist");
    std::fs::write(&ml, &list).map_err(|e| Error::Step {
        step: STEPS[0],
        message: format!("{}: {e}", ml.display()),
    })?;
    let _ = m.exec.output(
        "systemctl",
        &["stop", "reflector.service", "reflector.timer"],
    );
    // ADR 0027 decision 3: with the system image on the medium nothing is
    // downloaded, so the network is not needed (the image carries the
    // package lists of the same snapshot).
    let has_image = crate::image::present(m);
    if has_image {
        progress(Event::Note(
            "the system image is on this medium: nothing will be downloaded".into(),
        ));
    } else {
        run(m, STEPS[0], "pacman", &["-Syy", "--noconfirm"])?;
    }
    progress(Event::Note(match hw {
        Ok((_, p)) if p.fired.is_empty() => {
            "hardware plan (ADR 0042): no row of the table fired on this machine".into()
        }
        Ok((_, p)) => format!(
            "hardware plan (ADR 0042): {}",
            p.fired
                .iter()
                .map(|f| f.row.as_str())
                .collect::<Vec<_>>()
                .join(", ")
        ),
        Err(why) => format!("hardware plan (ADR 0042): none ({why}); the base set is installed"),
    }));

    // ADR 0069 decision 4, audit IC-1: the disk at the confirmed path is
    // read again right before anything of it is touched. A removable disk
    // is named in the order it was found, so another can have taken the
    // name since the summary (or since the run *Run again* repeats):
    // nothing starts on a disk that is not the one confirmed.
    crate::disks::still_there(m, &plan.disk)
        .map_err(|why| Error::Disk(format!("{why} {NOT_THE_DISK}")))?;

    // 1. Nothing of the disk may be mounted (ours from an earlier run);
    // the whole disk is erased, or only Simurvan's own partitions of an
    // unfinished free-space install are removed (ADR 0023 decision 1).
    begin(1, progress);
    release_previous(m, env);
    // The disk's partitions before anything is removed (ADR 0066): a
    // Simurvan firmware entry on one of them that is gone at step 10 was
    // this disk's and is removed; one on a partition never seen here may be
    // on a disk unplugged for the install, and is kept.
    let partitions_before = crate::firmware::partuuids(&run(
        m,
        STEPS[1],
        "lsblk",
        &["-l", "-n", "-o", "PARTUUID", disk],
    )?);
    // A failing lsblk is no empty list (audit IL-07): the checks below
    // would pass on nothing.
    let held = run(
        m,
        STEPS[1],
        "lsblk",
        &["-n", "-l", "-p", "-o", "PATH,MOUNTPOINTS", disk],
    )?;
    if let Some(l) = held.lines().find(|l| l.split_whitespace().nth(1).is_some()) {
        return Err(Error::Step {
            step: STEPS[1],
            message: format!(
                "still mounted: {} (close what uses it, or restart the ISO)",
                l.trim()
            ),
        });
    }
    match &plan.target {
        Target::Disk => {
            stop_holders(m, disk)?;
            // Each old partition's own signatures (an LVM label, a RAID
            // superblock, LUKS) first, so nothing reassembles them when
            // the new table is read.
            let parts = run(
                m,
                STEPS[1],
                "lsblk",
                &["-l", "-n", "-p", "-o", "TYPE,PATH", disk],
            )?;
            for l in parts.lines() {
                let mut w = l.split_whitespace();
                if let (Some("part"), Some(p)) = (w.next(), w.next()) {
                    run(m, STEPS[1], "wipefs", &["-a", "-f", p])?;
                }
            }
            run(m, STEPS[1], "wipefs", &["-a", "-f", disk])?;
            run(m, STEPS[1], "sgdisk", &["--zap-all", disk])?;
        }
        Target::Free { gap, .. } => {
            for n in free_space_leftovers(m, disk, gap)? {
                run(m, STEPS[1], "sgdisk", &["-d", &n.to_string(), disk])?;
            }
        }
    }

    // 2. GPT: the EFI system partition, then Simurvan's partition.
    begin(2, progress);
    let (esp, root) = match &plan.target {
        Target::Disk => {
            run(
                m,
                STEPS[2],
                "sgdisk",
                &[
                    "-n",
                    "1:1MiB:+1GiB",
                    "-t",
                    "1:ef00",
                    "-c",
                    &format!("1:{ESP_NAME_UNFINISHED}"),
                    "-n",
                    "2:0:0",
                    "-t",
                    &format!("2:{}", m.arch.root_partition_type()),
                    "-c",
                    &format!("2:{ROOT_NAME_UNFINISHED}"),
                    disk,
                ],
            )?;
            run(m, STEPS[2], "partprobe", &[disk])?;
            settle(m, STEPS[2], &|| disk_devices(m, STEPS[2], disk), progress)?;
            partitions(m, disk)?
        }
        Target::Free { gap, esp, root, .. } => {
            let esp_end = gap.start + crate::plan::ESP_SIZE / gap.sector - 1;
            if esp_end >= gap.end {
                return Err(Error::Step {
                    step: STEPS[2],
                    message: "the free space is smaller than planned".into(),
                });
            }
            run(
                m,
                STEPS[2],
                "sgdisk",
                &[
                    "-n",
                    &format!("{esp}:{}:{esp_end}", gap.start),
                    "-t",
                    &format!("{esp}:ef00"),
                    "-c",
                    &format!("{esp}:{ESP_NAME_UNFINISHED}"),
                    "-n",
                    &format!("{root}:{}:{}", esp_end + 1, gap.end),
                    "-t",
                    &format!("{root}:{}", m.arch.root_partition_type()),
                    "-c",
                    &format!("{root}:{ROOT_NAME_UNFINISHED}"),
                    disk,
                ],
            )?;
            run(m, STEPS[2], "partprobe", &[disk])?;
            settle(m, STEPS[2], &|| disk_devices(m, STEPS[2], disk), progress)?;
            named_partitions(m, disk, *esp, *root)?
        }
    };

    // 3. File systems; Simurvan's partition encrypted first when chosen
    // (ADR 0024): the passphrase from a file in RAM, never a command line.
    begin(3, progress);
    run(
        m,
        STEPS[3],
        "mkfs.fat",
        &["-F", "32", "-n", "SIMURVAN", &esp],
    )?;
    let root_part = root.clone();
    let fs_dev = if a.encrypt {
        let key = work.join("luks-key");
        write_secret(&key, &a.passphrase).map_err(|e| Error::Step {
            step: STEPS[3],
            message: e,
        })?;
        let k = key.to_string_lossy().into_owned();
        let asked = luks_memory_kib(m);
        let memory = asked.map(|kib| kib.to_string());
        let mut format = vec![
            "luksFormat",
            "--type",
            "luks2",
            "--batch-mode",
            "--pbkdf",
            "argon2id",
        ];
        if let Some(kib) = &memory {
            format.extend(["--pbkdf-memory", kib.as_str()]);
        }
        format.extend(["--label", ROOT_NAME, "--key-file", &k, &root]);
        let r = run(m, STEPS[3], "cryptsetup", &format)
            .and_then(|_| {
                // A second key slot for the recovery key. It has ~159 bits of
                // its own, so a quick PBKDF2 is enough and opening with it
                // does not wait seconds.
                let rk = new_recovery_key().map_err(|e| Error::Step {
                    step: STEPS[3],
                    message: format!("no recovery key: {e}"),
                })?;
                let shown = m.path(RECOVERY_KEY);
                write_secret(&shown, &rk).map_err(|e| Error::Step {
                    step: STEPS[3],
                    message: e,
                })?;
                run(
                    m,
                    STEPS[3],
                    "cryptsetup",
                    &[
                        "luksAddKey",
                        "--batch-mode",
                        "--pbkdf",
                        "pbkdf2",
                        "--iter-time",
                        "200",
                        "--key-file",
                        &k,
                        &root,
                        &shown.to_string_lossy(),
                    ],
                )
            })
            .and_then(|_| {
                // ADR 0032: the tuning is stored in the LUKS2 header
                // (--persistent), so every later open (boot, rescue) uses it.
                let mut args = vec!["open", "--key-file", &k];
                let tuning = luks_tuning(m, disk);
                if !tuning.is_empty() {
                    args.push("--persistent");
                    args.extend(tuning);
                }
                args.extend([root.as_str(), MAPPER]);
                run(m, STEPS[3], "cryptsetup", &args)
            });
        let _ = std::fs::remove_file(&key);
        r?;
        progress(Event::Note(luks_cost_note(m, &root, asked)));
        format!("/dev/mapper/{MAPPER}")
    } else {
        root.clone()
    };
    // ADR 0088: with the block image on the medium, step 7 writes the
    // root file system whole (its subvolumes in it); none is made here.
    // Should it not be written after all, the file system is made then.
    let block_first = has_image && crate::image::block_present(m);
    if block_first {
        progress(Event::Note(
            "the block image is on this medium: step 7 writes the root file system (ADR 0088)"
                .into(),
        ));
    } else {
        mkfs_root(m, STEPS[3], &fs_dev)?;
    }
    let root = fs_dev;

    // 4. Subvolumes, mounted by name (a rolled-back @ is a new subvolume).
    begin(4, progress);
    let mut root_ready = !block_first;
    if root_ready {
        mount_root(m, STEPS[4], &root, &esp, mnt, true)?;
    } else {
        progress(Event::Note(
            "the subvolumes come with the block image (step 7)".into(),
        ));
    }

    // 5. ADR 0019: every package into the new system's own cache first, the
    // archive behind each mirror, before anything is installed.
    begin(5, progress);
    if root_ready {
        target_mounted(m, STEPS[5], mnt, &root, &esp)?;
    }
    let found = if has_image {
        let f = crate::image::open(m).map_err(|message| Error::Step {
            step: STEPS[5],
            message: format!("the system image on this medium: {message}"),
        })?;
        if f.is_none() {
            // The medium went away since step 0 (a USB stick pulled out
            // after the copy to RAM): download after all.
            progress(Event::Note(
                "the medium is no longer there: downloading the packages instead".into(),
            ));
            run(m, STEPS[5], "pacman", &["-Syy", "--noconfirm"])?;
        }
        f
    } else {
        None
    };
    // The block image was left to step 7 but cannot be written after all
    // (the medium went away, or carries no block image now): the file
    // system is made here, as without it.
    if !root_ready && found.as_ref().and_then(|f| f.block.as_ref()).is_none() {
        progress(Event::Note(
            "the block image is no longer on this medium: making the file system instead".into(),
        ));
        mkfs_root(m, STEPS[5], &root)?;
        mount_root(m, STEPS[5], &root, &esp, mnt, true)?;
        target_mounted(m, STEPS[5], mnt, &root, &esp)?;
        root_ready = true;
    }
    // The hardware part (ADR 0042 H2a): decided with the packages, so its
    // packages join the base set's one download and one transaction.
    let mut hwd = Decision::unavailable(arch, Source::Image, "not decided yet");
    // The pacman configuration that reads [simurvan-nonfree] (ADR 0043),
    // when a row of it is in the transaction.
    let mut nonfree_conf: Option<String> = None;
    let mut base = if let Some(f) = &found {
        progress(Event::Note(format!(
            "the system image is as built ({} files come from the live system)",
            f.shared.len()
        )));
        Vec::new()
    } else {
        let base = packages(m, env)?;
        let fr = fetch_root(m, &work)?;
        (hwd, nonfree_conf) = decide_pacstrap(m, env, &fr, &work, hw, arch, &base);
        let all = hwi::pacstrap_list(&base, &hwd);
        if let Err(e) = download(m, env, mnt, &fr, nonfree_conf.as_deref(), &all) {
            if hwd.added.is_empty() {
                return Err(e);
            }
            let why = format!(
                "downloading the hardware packages failed ({}); the base set alone is downloaded",
                why(&e)
            );
            progress(Event::Note(format!("hardware: {why}")));
            // A download that failed: the first boot with a network tries
            // again (ADR 0045).
            hwd.fall_back(&why, true);
            nonfree_conf = None;
            download(m, env, mnt, &fr, None, &base)?;
        }
        base
    };

    // 6. The base system: unpacked from the image, or pacstrap reading the
    // new system's cache (its default without -c).
    begin(6, progress);
    if root_ready {
        target_mounted(m, STEPS[6], mnt, &root, &esp)?;
    }
    if let Some(f) = &found {
        if root_ready {
            unpack(m, env, mnt, f, progress)?;
        } else {
            // The block image is written to the partition as raw bytes,
            // and its fallback makes a file system there: both only while
            // the disk under it is still the one confirmed (audit IC-1).
            crate::disks::still_there(m, &plan.disk).map_err(|why| Error::Step {
                step: STEPS[6],
                message: format!("{why} The block image was not written."),
            })?;
            install_block_or_files(m, env, mnt, &root, &esp, f, progress)?;
        }
        // Nothing is downloaded with the image (ADR 0027): a row applies
        // when the image already holds all its packages, or the medium's
        // driver cache holds what the image lacks (ADR 0045); the rest is
        // left for the first boot with a network.
        let held: Vec<String> = hwi::installed_names(&m.path(mnt)).into_iter().collect();
        let cache = crate::driver_cache::open_at(m, f.medium_root());
        hwd = match hw {
            Ok((t, p)) => Decision::decide(
                t,
                p.clone(),
                arch,
                Source::Image,
                &held,
                &mut hwi::Checks {
                    arch: &mut |miss| match &cache {
                        Ok(Some(c)) => c.index.files_for(miss).map(|_| ()).map_err(|lack| {
                            hwi::not_in_cache(miss, &format!("it lacks {}", lack.join(", ")))
                        }),
                        Ok(None) => Err(hwi::not_in_cache(miss, "this medium has none")),
                        Err(e) => Err(hwi::not_in_cache(miss, &format!("not used: {e}"))),
                    },
                    nonfree: &mut |_, nf| Err(hwi::nonfree_not_in_image(nf)),
                },
            ),
            Err(why) => Decision::unavailable(arch, Source::Image, why),
        };
        if let (Ok(Some(c)), false) = (&cache, hwd.added.is_empty()) {
            match from_cache(m, env, mnt, c, &hwd.added, progress) {
                Ok(names) => hwd.cached = names,
                Err(e) => {
                    // The base system is unpacked and whole; the rows wait
                    // for the first boot, which downloads them.
                    let why = format!("installing from the driver cache failed ({e})");
                    progress(Event::Note(format!("hardware: {why}")));
                    hwd.fall_back_added(&why, &held);
                }
            }
        }
        // What the image holds is the base the hardware part is counted
        // against from here on (audit IL-04): a row demoted below must not
        // turn the image's own packages into "added".
        base = held;
    } else {
        let pkgs = hwi::pacstrap_list(&base, &hwd);
        let mut args = Vec::new();
        // [simurvan-nonfree] (ADR 0043): only for the transaction that
        // takes its packages; the new system's pacman.conf is pacman's own
        // until step 9.
        if let Some(c) = &nonfree_conf {
            args.extend(["-C", c.as_str()]);
        }
        args.extend(["-K", mnt]);
        args.extend(pkgs.iter().map(String::as_str));
        if let Err(e) = run(m, STEPS[6], "pacstrap", &args) {
            if hwd.added.is_empty() {
                return Err(e);
            }
            // The base set alone, as it would have been without the plan:
            // the hardware never costs the install.
            let why = format!(
                "pacstrap with the hardware packages failed ({}); the base set alone is installed",
                why(&e)
            );
            progress(Event::Note(format!("hardware: {why}")));
            hwd.fall_back(&why, false);
            let mut args = vec!["-K", mnt];
            args.extend(base.iter().map(String::as_str));
            run(m, STEPS[6], "pacstrap", &args)?;
        }
    }
    // The keyring is being made in the background (ADR 0051) only when the
    // image was unpacked; pacstrap -K made it itself.
    let keyring_beside = found.is_some();
    drop(found);
    // pacman saying so is not proof: each applied row's packages must be in
    // the new system's database, or the row waits (and its services and
    // arguments with it).
    hwd.verify(&hwi::installed_names(&m.path(mnt)), &base);
    // A module the plan builds with DKMS (ADR 0068 decision 3) must be
    // there for every kernel the new system has: DKMS's hook built it in
    // the transaction, and does not stop it when it fails. Said, kept in
    // the record; the install goes on.
    for line in hwd.verify_modules(
        &|modules| simurvan_system::dkms::gaps(&m.path(mnt), modules, None),
        &base,
    ) {
        progress(Event::Note(format!("hardware: {line}")));
    }
    // The bulk of the system is written: back to the level the system
    // keeps (ADR 0051), for the rest of the install and for genfstab, which
    // copies it into fstab. btrfs takes it for every mount of the file
    // system at once.
    run(
        m,
        STEPS[6],
        "mount",
        &["-o", &format!("remount,{SYSTEM_COMPRESS}"), mnt],
    )?;
    let fstab = run(m, STEPS[6], "genfstab", &["-U", mnt])?;
    let fstab = unpin(&fstab);
    if !fstab
        .lines()
        .any(|l| l.split_whitespace().nth(1) == Some("/.snapshots"))
    {
        return Err(Error::Step {
            step: STEPS[6],
            message: "the new fstab has no /.snapshots line".into(),
        });
    }
    write(m, env, STEPS[6], "/etc/fstab", &fstab)?;

    // 7.
    begin(7, progress);
    target_mounted(m, STEPS[7], mnt, &root, &esp)?;
    // The medium's verdict goes with the system (ADR 0025): what it was
    // installed from, for doctor and bug reports.
    write(
        m,
        env,
        STEPS[7],
        crate::medium::INSTALLED_RECORD,
        &format!("{}# {}\n", medium.render(), medium.summary()),
    )?;
    // And the hardware report it showed (ADR 0025 decision 3).
    if let Some(r) = hardware {
        write(
            m,
            env,
            STEPS[7],
            crate::hardware::INSTALLED_RECORD,
            &r.render(),
        )?;
    }
    // The plan's module lines (ADR 0042 H2a), one generated file, before
    // step 9 builds the initramfs so modconf carries them.
    if let Some(text) = hwd.modprobe_conf() {
        match write(m, env, STEPS[7], hwi::MODPROBE, &text) {
            Ok(()) => hwd.modprobe_file = Some(text),
            Err(e) => {
                let why = format!("{} not written: {e}", hwi::MODPROBE);
                progress(Event::Note(format!("hardware: {why}")));
                hwd.fallback.push(why);
            }
        }
    }
    write(
        m,
        env,
        STEPS[7],
        "/etc/hostname",
        &format!("{}\n", a.hostname),
    )?;
    write(
        m,
        env,
        STEPS[7],
        "/etc/hosts",
        &format!(
            "127.0.0.1 localhost\n::1 localhost\n127.0.1.1 {0}.localdomain {0}\n",
            a.hostname
        ),
    )?;
    write(m, env, STEPS[7], "/etc/locale.gen", "en_US.UTF-8 UTF-8\n")?;
    write(m, env, STEPS[7], "/etc/locale.conf", "LANG=en_US.UTF-8\n")?;
    write(
        m,
        env,
        STEPS[7],
        "/etc/vconsole.conf",
        &format!("KEYMAP={}\n", a.keymap),
    )?;
    // The same keyboard on the login screen and the desktop (Hyprland):
    // a password typed on the console during the install is then typed
    // the same way everywhere. The table is the new system's own. Persian
    // follows only on a machine set up in Tehran's time zone (ADR 0078).
    let table_path = m.path(&format!("{}{}", env.mnt, regions::KBD_MODEL_MAP));
    let table = std::fs::read_to_string(&table_path).map_err(|e| Error::Step {
        step: STEPS[7],
        message: format!("{}: {e}", table_path.display()),
    })?;
    let xkb = regions::xkb_for(&table, &a.keymap).ok_or_else(|| Error::Step {
        step: STEPS[7],
        message: format!(
            "keyboard {}: no graphical layout for it in {}",
            a.keymap,
            regions::KBD_MODEL_MAP
        ),
    })?;
    write(
        m,
        env,
        STEPS[7],
        "/etc/simurvan/keyboard.lua",
        &regions::keyboard_lua(&xkb, &a.timezone),
    )?;
    // zram: the simurvan package's drop-in (ADR 0390).
    chroot(m, env, STEPS[7], &["locale-gen"])?;
    chroot(
        m,
        env,
        STEPS[7],
        &[
            "ln",
            "-sf",
            &format!("/usr/share/zoneinfo/{}", a.timezone),
            "/etc/localtime",
        ],
    )?;
    // Other systems on the machine (ADR 0023), looked for once, here: the
    // hardware clock follows Microsoft's boot manager (ADR 0062) and step 10 puts them all
    // in Limine's menu. One that cannot be looked into is left out, never
    // a reason to stop, and said (ADR 0062 decision 5).
    // The EFI partition's own GUID, or why it could not be read: step 10's
    // firmware entry is refused with that reason, never guessed (audit
    // IL-09).
    let own = match m
        .exec
        .output("blkid", &["-s", "PARTUUID", "-o", "value", &esp])
    {
        Ok(s) if !s.trim().is_empty() => Ok(s.trim().to_owned()),
        Ok(_) => Err("the EFI partition has no partition GUID".to_owned()),
        Err(e) => Err(format!(
            "the EFI partition's partition GUID could not be read ({})",
            first_line(&e.to_string())
        )),
    };
    // The root records its own EFI partition, so a repair from the ISO
    // mounts that one even beside another install's on the same disk
    // (ADR 0098, audit IC-4). Without a GUID nothing is recorded, and the
    // repair refuses when the disk has more than one.
    if let Ok(id) = &own {
        write(
            m,
            env,
            STEPS[7],
            crate::rescue::ESP_RECORD,
            &format!("{}\n", id.to_ascii_lowercase()),
        )?;
    }
    let scratch = format!("{}/esp", env.work.to_string_lossy());
    let others = other_systems(m, own.as_deref().ok(), &scratch, progress);
    hardware_clock(
        m,
        env,
        others.iter().any(limine::Chain::is_microsoft_boot_manager),
        progress,
    )?;
    chroot(
        m,
        env,
        STEPS[7],
        &[
            "systemctl",
            "enable",
            "NetworkManager.service",
            "systemd-timesyncd.service",
        ],
    )?;
    // Wi-Fi joined on the ISO (iwd) is known to the new system's
    // NetworkManager too: online at the first start, no password typed
    // twice. Never journaled: only the count and the names are said.
    let wifi = wifi_profiles(&m.path(IWD_DIR));
    for (file, text) in &wifi {
        let p = m.path(&format!(
            "{}/etc/NetworkManager/system-connections/{file}",
            env.mnt
        ));
        write_secret(&p, text).map_err(|message| Error::Step {
            step: STEPS[7],
            message,
        })?;
    }
    if !wifi.is_empty() {
        progress(Event::Note(format!(
            "Wi-Fi kept for the new system: {}",
            wifi.iter()
                .map(|(f, _)| f.trim_end_matches(".nmconnection"))
                .collect::<Vec<_>>()
                .join(", ")
        )));
    }
    write(
        m,
        env,
        STEPS[7],
        "/etc/mkinitcpio.conf.d/simurvan.conf",
        &hooks(a.encrypt),
    )?;
    // A fallback image beside the autodetected one (ADR 0035): every
    // storage and input driver, only this machine's GPU drivers. Built by
    // `mkinitcpio -P` in step 9, with the simurvan package's simurvan-kms
    // hook; Limine gets its entry in step 10.
    write(
        m,
        env,
        STEPS[7],
        simurvan_system::state::PRESET,
        simurvan_system::state::FALLBACK_PRESET,
    )?;
    // The modules of this machine's keyboards (ADR 0033), read from the
    // live system's sysfs: the same hardware the new system starts on.
    let keyboard = simurvan_system::input::keyboard_modules(&m.root);
    if !keyboard.is_empty() {
        write(
            m,
            env,
            STEPS[7],
            simurvan_system::input::CONF,
            &simurvan_system::input::conf(&keyboard),
        )?;
    }
    // Simurvan's boot screen (ADR 0023 decision 5): its theme comes with
    // the simurvan package (step 9), so the initramfs is built after it.
    // Written on every install, so a root encrypted later finds it set
    // (PLYMOUTHD_CONF); Plymouth runs only where the command line asks
    // for it (ADR 0180).
    write(
        m,
        env,
        STEPS[7],
        "/etc/plymouth/plymouthd.conf",
        PLYMOUTHD_CONF,
    )?;

    // 8. The password is hashed from a file in RAM, never on the target.
    begin(8, progress);
    target_mounted(m, STEPS[8], mnt, &root, &esp)?;
    let pw = work.join("pw");
    write_secret(&pw, &a.password).map_err(|e| Error::Step {
        step: STEPS[8],
        message: e,
    })?;
    let hash = m
        .exec
        .output("openssl", &["passwd", "-6", "-in", &pw.to_string_lossy()]);
    let _ = std::fs::remove_file(&pw);
    let hash = hash.map_err(step_err(STEPS[8]))?.trim().to_owned();
    // `chpasswd` reads `user:hash` lines: a hash with a colon or a line
    // break in it would be read as something else.
    if !hash.starts_with("$6$") || hash.contains([':', '\n']) {
        return Err(Error::Step {
            step: STEPS[8],
            message: "openssl did not return a SHA-512 crypt hash".into(),
        });
    }
    chroot(
        m,
        env,
        STEPS[8],
        &[
            "useradd",
            "-m",
            "-G",
            "wheel",
            "-s",
            "/bin/bash",
            "-c",
            a.fullname.trim(),
            &a.username,
        ],
    )?;
    // The hash goes to chpasswd on standard input, never as an argument
    // (`usermod -p HASH` showed it in /proc/PID/cmdline; audit IC-9).
    chroot_with_input(
        m,
        env,
        STEPS[8],
        &["chpasswd", "-e"],
        &format!("{}:{hash}\n", a.username),
    )?;
    write(
        m,
        env,
        STEPS[8],
        "/etc/sudoers.d/10-wheel",
        "%wheel ALL=(ALL:ALL) ALL\n",
    )?;
    chroot(
        m,
        env,
        STEPS[8],
        &["chmod", "0440", "/etc/sudoers.d/10-wheel"],
    )?;
    chroot(m, env, STEPS[8], &["visudo", "-c"])?;

    // 9. Simurvan's packages from the ISO, its repository, snapper, login.
    // Its own builds of the snapshot's quickshell, hyprland, plymouth and
    // greetd (ADR 0015, 0038, 0049) replace the snapshot's; simurvan-nvim
    // is Simurvan's Neovim, its plugins and parsers (ADR 0235), and
    // yaru-icon-theme the desktop's icon theme (ADR 0236), yay the
    // terminal's AUR helper (ADR 0362), simurvan-themes the themes the
    // desktop ships with (ADR 0401).
    begin(9, progress);
    target_mounted(m, STEPS[9], mnt, &root, &esp)?;
    let mut files = Vec::new();
    for p in [
        "simurvan-keyring-",
        "simurvan-snapshot-",
        "quickshell-",
        "hyprland-",
        "plymouth-",
        "greetd-",
        "simurvan-nvim-",
        "yaru-icon-theme-",
        "yay-",
        "simurvan-themes-",
        "simurvan-",
    ] {
        let f = iso_pkg(m, env, STEPS[9], p)?;
        let name = f
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        // The image already holds exactly this build (iso/make-image.sh
        // checks it): what `--needed` would skip is not copied over first
        // (ADR 0039). `pacman -Qkk` below checks its files either way.
        if installed_build(&m.path(mnt), &name) {
            continue;
        }
        run(
            m,
            STEPS[9],
            "install",
            &[
                "-Dm644",
                &f.to_string_lossy(),
                &format!("{mnt}/var/tmp/{name}"),
            ],
        )?;
        files.push(format!("/var/tmp/{name}"));
    }
    if !files.is_empty() {
        if keyring_beside {
            keyring_wait(m, env, STEPS[9])?;
        }
        let mut args = vec!["pacman", "-U", "--noconfirm", "--needed"];
        args.extend(files.iter().map(String::as_str));
        chroot(m, env, STEPS[9], &args)?;
    }
    for f in &files {
        let _ = std::fs::remove_file(m.path(&format!("{mnt}{f}")));
    }
    for p in [
        "simurvan",
        "simurvan-keyring",
        "simurvan-snapshot",
        "quickshell",
        "hyprland",
        "plymouth",
        "greetd",
        "simurvan-nvim",
        "yaru-icon-theme",
        "yay",
        "simurvan-themes",
    ] {
        chroot(m, env, STEPS[9], &["pacman", "-Qkk", p])?;
    }
    run(
        m,
        STEPS[9],
        "bash",
        &[
            &env.share.join("packaging/pacman-repo.sh").to_string_lossy(),
            &format!("{mnt}/etc/pacman.conf"),
        ],
    )?;
    // pacman-repo.sh adds [simurvan-nonfree] when, and only when, one of its
    // packages is installed (ADR 0043): read back, never assumed.
    let has_nonfree =
        std::fs::read_to_string(m.path(&format!("{mnt}/etc/pacman.conf"))).is_ok_and(|c| {
            c.lines()
                .any(|l| l.trim() == format!("[{}]", hwi::NONFREE_REPO))
        });
    if let Some(r) = hwd.nonfree_repo.as_mut() {
        r.in_pacman_conf = has_nonfree;
    }
    if !hwd.nonfree.is_empty() && !has_nonfree {
        let why = format!(
            "[{}] is not in the new system's pacman.conf: {} will not get updates",
            hwi::NONFREE_REPO,
            hwd.nonfree.join(", ")
        );
        progress(Event::Note(format!("hardware: {why}")));
        hwd.fallback.push(why);
    }
    run(
        m,
        STEPS[9],
        "cp",
        &["-rT", &env.share.join("rootfs").to_string_lossy(), mnt],
    )?;
    // snapper's .snapshots inside @ is replaced by @snapshots (Arch wiki).
    run(m, STEPS[9], "umount", &[&format!("{mnt}/.snapshots")])?;
    run(m, STEPS[9], "rmdir", &[&format!("{mnt}/.snapshots")])?;
    chroot(
        m,
        env,
        STEPS[9],
        &["snapper", "--no-dbus", "-c", "root", "create-config", "/"],
    )?;
    run(
        m,
        STEPS[9],
        "btrfs",
        &["subvolume", "delete", &format!("{mnt}/.snapshots")],
    )?;
    run(
        m,
        STEPS[9],
        "install",
        &["-d", "-m", "750", &format!("{mnt}/.snapshots")],
    )?;
    run(
        m,
        STEPS[9],
        "mount",
        &[
            "-t",
            "btrfs",
            "-o",
            "subvol=@snapshots,compress=zstd,noatime",
            &root,
            &format!("{mnt}/.snapshots"),
        ],
    )?;
    run(m, STEPS[9], "chmod", &["750", &format!("{mnt}/.snapshots")])?;
    chroot(
        m,
        env,
        STEPS[9],
        &[
            "snapper",
            "--no-dbus",
            "-c",
            "home",
            "create-config",
            "/home",
        ],
    )?;
    // What every Simurvan machine has (ADR 0222, baseline.conf, which
    // `simurvan update` holds installed machines to as well): its units
    // enabled, then the first-boot units, which only a new install runs,
    // and the weekly TRIM (ADR 0029, fact fstrim).
    let baseline = simurvan_system::baseline::compiled();
    let mut enable = vec!["systemctl", "enable"];
    enable.extend(simurvan_system::baseline::enabled(&baseline));
    enable.extend([
        "simurvan-firstboot.service",
        "simurvan-apps-online.service",
        simurvan_system::state::FSTRIM_TIMER,
    ]);
    chroot(m, env, STEPS[9], &enable)?;
    // Firmware (ADR 0221, ADR 0068 decision 5), from the same lines:
    // fwupd's settings (share nothing with the local network), the LVFS
    // remote off until the person says yes, and nothing that asks the
    // network on its own: fwupd's refresh timer and passim, its peer
    // cache, masked (no consent is asked before the first boot).
    for (mode, source, target) in simurvan_system::baseline::configs(&baseline) {
        let mode = format!("{mode:04o}");
        chroot(m, env, STEPS[9], &["install", "-m", &mode, source, target])?;
    }
    let mut mask = vec!["systemctl", "mask"];
    mask.extend(simurvan_system::baseline::masked(&baseline, false));
    if mask.len() > 2 {
        chroot(m, env, STEPS[9], &mask)?;
    }
    // What this machine has of the base set, so a package, unit or file
    // the person later removes on purpose is theirs (ADR 0222 decision 3).
    {
        let target_root = m.path(mnt);
        let all = packages(m, env).unwrap_or_default();
        let record = simurvan_system::baseline::install_record(&target_root, &all);
        write(m, env, STEPS[9], simurvan_system::baseline::RECORD, &record)?;
    }
    // The rows left for the first boot with a network (ADR 0045): their
    // timer, which installs them once a network is there. A refusal is a
    // note: the rows stay pending and doctor names them.
    if !hwd.later.is_empty()
        && let Err(e) = chroot(
            m,
            env,
            STEPS[9],
            &["systemctl", "enable", HARDWARE_LATER_TIMER],
        )
    {
        let why = format!("enabling {HARDWARE_LATER_TIMER} failed: {}", why(&e));
        progress(Event::Note(format!("hardware: {why}")));
        hwd.fallback.push(why);
    }
    // The plan's services (ADR 0042 H2a): only units the new system has,
    // and a refusal is a note, never a failed install.
    if !hwd.services.is_empty() {
        let target_root = m.path(mnt);
        let (have, lack): (Vec<String>, Vec<String>) = hwd
            .services
            .iter()
            .cloned()
            .partition(|u| unit_exists(&target_root, u));
        if !lack.is_empty() {
            let why = format!("no unit file for {}: not enabled", lack.join(", "));
            progress(Event::Note(format!("hardware: {why}")));
            hwd.fallback.push(why);
        }
        if !have.is_empty() {
            let mut args = vec!["systemctl", "enable"];
            args.extend(have.iter().map(String::as_str));
            match chroot(m, env, STEPS[9], &args) {
                Ok(_) => hwd.enabled = have,
                Err(e) => {
                    let why = format!("enabling {} failed: {}", have.join(", "), why(&e));
                    progress(Event::Note(format!("hardware: {why}")));
                    hwd.fallback.push(why);
                }
            }
        }
    }
    chroot(
        m,
        env,
        STEPS[9],
        &[
            "systemctl",
            "is-enabled",
            "--quiet",
            "simurvan-update-recover.service",
        ],
    )?;
    // Only the caches that are out of date (the fonts added above): the
    // image's own were built with it (ADR 0039).
    chroot(m, env, STEPS[9], &["fc-cache"])?;
    // The machine layer (ADR 0028): each screen's scale and the GPU's
    // fallbacks in /etc/simurvan, from this machine's /sys, so the first
    // login is already right. simurvan-machine.service writes it again at
    // every boot, so a failure here does not stop the install.
    let _ = chroot(m, env, STEPS[9], &["simurvan", "machine", "detect"]);
    chroot(
        m,
        env,
        STEPS[9],
        &[
            "runuser",
            "-l",
            &a.username,
            "-c",
            "/usr/share/simurvan/bin/setup-user",
        ],
    )?;
    // The initramfs, with the keymap, Plymouth and Simurvan's boot screen
    // and, for an encrypted root, sd-encrypt (ADR 0023, 0024).
    // `mkinitcpio -P`, the preset's two images one after the other: built
    // side by side they were not measurably faster on the CI runners' two
    // vCPUs (ADR 0039).
    chroot(m, env, STEPS[9], &["mkinitcpio", "-P"])?;
    // The keyring made beside steps 7 to 9 (ADR 0051) is whole before the
    // boot loader, the checks and the snapshot "as installed".
    if keyring_beside {
        keyring_wait(m, env, STEPS[9])?;
    }
    if a.encrypt {
        keyboard_in_images(m, env, &keyboard)?;
    }

    // 10. Limine (ADR 0021), through the same module update and doctor use.
    begin(10, progress);
    target_mounted(m, STEPS[10], mnt, &root, &esp)?;
    // The new system is this machine's: the live system's architecture.
    let target = Machine {
        root: m.path(mnt),
        exec: &m.exec,
        arch: m.arch,
    };
    let uuid = run(m, STEPS[10], "blkid", &["-s", "UUID", "-o", "value", &root])?
        .trim()
        .to_owned();
    if uuid.is_empty() {
        return Err(Error::Step {
            step: STEPS[10],
            message: format!("no file system UUID on {root}"),
        });
    }
    let luks = if a.encrypt {
        let l = run(
            m,
            STEPS[10],
            "blkid",
            &["-s", "UUID", "-o", "value", &root_part],
        )?
        .trim()
        .to_owned();
        if l.is_empty() {
            return Err(Error::Step {
                step: STEPS[10],
                message: format!("no LUKS UUID on {root_part}"),
            });
        }
        Some(l)
    } else {
        None
    };
    // The plan's kernel arguments (ADR 0042 H2a) after the installer's own,
    // each once; one that would give a key a second value is left out and
    // said, and every other one is still written (audit IC-13).
    let merged = hwi::merge_cmdline(&cmdline(&uuid, luks.as_deref()), &hwd.cmdline);
    if !merged.refused.is_empty() {
        let why = format!(
            "kernel arguments not written: {} (the others are)",
            merged.refused.join("; ")
        );
        progress(Event::Note(format!("hardware: {why}")));
        hwd.fallback.push(why);
    }
    let cmdline = merged.line;
    hwd.kernel_cmdline = Some(cmdline.clone());
    // The other systems found in step 7 go into Limine's menu (ADR 0023).
    for o in &others {
        progress(Event::Note(format!(
            "{} found: it will be in the boot menu",
            o.comment
        )));
    }
    install_limine(&target, others, &cmdline).map_err(step_err(STEPS[10]))?;
    // The first copy of the kernel files in @; the pacman hook keeps it current.
    chroot(m, env, STEPS[10], &["simurvan", "boot", "backup"])?;
    // What the hardware part did, for the person (the journal) and for the
    // new system (ADR 0042 H2a): in the factory snapshot step 11 takes.
    for l in hwd.summary() {
        progress(Event::Note(format!("hardware: {l}")));
    }
    if let Err(e) = write(m, env, STEPS[10], hwi::RECORD, &hwd.to_json()) {
        progress(Event::Note(format!(
            "hardware: {} not written: {e}",
            hwi::RECORD
        )));
    }

    // 11.
    begin(11, progress);
    target_mounted(m, STEPS[11], mnt, &root, &esp)?;
    let problems = verify(&target, mnt);
    if !problems.is_empty() {
        return Err(Error::Step {
            step: STEPS[11],
            message: problems.join("; "),
        });
    }
    // Everything written so far is on the disk before the mark that says
    // so (ADR 0039): no file is synced as it is written, so this one sync
    // is what makes a power cut leave either an unmarked install (run it
    // again) or a whole marked one, never a marked one missing files.
    run(m, STEPS[11], "sync", &[])?;
    write(
        m,
        env,
        STEPS[11],
        "/var/lib/simurvan/installed",
        "verified by simurvan-installer\n",
    )?;
    // The system as installed, kept for good (no cleanup algorithm): what
    // `simurvan rollback --factory` and the ISO's repair go back to; /home
    // is its own subvolume and stays.
    chroot(
        m,
        env,
        STEPS[11],
        &[
            "snapper",
            "--no-dbus",
            "-c",
            "root",
            "create",
            "--description",
            simurvan_system::snapper::FACTORY,
            "--userdata",
            "important=yes",
        ],
    )?;
    run(m, STEPS[11], "sync", &[])?;
    // The firmware starts Simurvan first only once it is checked, marked
    // and kept (ADR 0031, audit RX-IN-3): a check that fails, or a cut
    // before here, leaves the machine starting what it started before.
    let part = match &plan.target {
        Target::Disk => "1".to_owned(),
        Target::Free { esp, .. } => esp.to_string(),
    };
    boot_entry(
        m,
        disk,
        &part,
        own.as_deref().map_err(String::as_str),
        &partitions_before,
        &plan.target,
        progress,
    );
    finish_names(m, disk, &plan.target, &esp, &root_part, progress)?;
    progress(Event::Done(11));
    Ok(())
}

/// The other systems on the machine for step 7 (ADR 0023, ADR 0062): what
/// [`limine::other_systems`] found. A search that fails, or an EFI partition
/// it could not look into, leaves those systems out as before (never a
/// stop), and the install says so in a note (ADR 0062 decision 5): what
/// failed and why, that the hardware clock stays on UTC unless Microsoft's
/// boot manager was found elsewhere, and that the boot menu lacks them.
fn other_systems<E: Exec>(
    m: &Machine<E>,
    own: Option<&str>,
    scratch: &str,
    progress: &mut dyn FnMut(Event),
) -> Vec<limine::Chain> {
    // The ESP was just formatted (step 3): there is no menu yet whose
    // entries an unreadable partition could keep (ADR 0062 decision 6).
    match limine::other_systems(m, own, scratch, &[]) {
        Ok(found) => {
            if !found.unread.is_empty() {
                let clock = if found
                    .chains
                    .iter()
                    .any(limine::Chain::is_microsoft_boot_manager)
                {
                    ""
                } else {
                    ", and a Microsoft Boot Manager on them did not set the hardware clock to local time: it stays on UTC"
                };
                progress(Event::Note(format!(
                    "EFI partitions that could not be looked into for other systems: {}; a system on them is not in the boot menu{clock}",
                    found
                        .unread
                        .iter()
                        .map(ToString::to_string)
                        .collect::<Vec<_>>()
                        .join(", ")
                )));
            }
            found.chains
        }
        Err(e) => {
            progress(Event::Note(format!(
                "the search for other systems on this machine failed ({}): none is in the boot menu, and the hardware clock stays on UTC as with no Microsoft Boot Manager; if one is on this machine, run `timedatectl set-local-rtc 1` and `simurvan boot config` in Simurvan",
                first_line(&e.to_string())
            )));
            Vec::new()
        }
    }
}

/// The hardware clock's time scale in the new system (ADR 0062): local
/// time when Microsoft's boot manager is on the machine, since the system
/// it starts keeps the clock in local time and a UTC clock would put that
/// system off by the zone's offset;
/// UTC otherwise, which needs no change at daylight saving. `/etc/adjtime`
/// says which, for `hwclock` and for systemd, which keeps the clock in
/// that scale from then on.
fn hardware_clock<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    local_rtc: bool,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    let (scale, flag) = if local_rtc {
        ("LOCAL", "--localtime")
    } else {
        ("UTC", "--utc")
    };
    write(
        m,
        env,
        STEPS[7],
        "/etc/adjtime",
        &format!("0.0 0 0.0\n0\n{scale}\n"),
    )?;
    if local_rtc {
        progress(Event::Note(
            "Microsoft Boot Manager found: the hardware clock keeps local time, as the system it starts does, so both show the same time".into(),
        ));
    }
    // Not essential (audit IM-04): a machine without a usable RTC (some
    // virtual machines and boards) makes hwclock fail, and timesyncd sets
    // the clock from the network anyway. The disk is already erased here.
    if let Err(e) = chroot(m, env, STEPS[7], &["hwclock", "--systohc", flag]) {
        progress(Event::Note(format!(
            "hwclock could not set the hardware clock ({}); the clock is set from the network once the new system is online",
            why(&e)
        )));
    }
    Ok(())
}

/// The install's last write (ADR 0054): its two partitions take their
/// finished names, so no later run of the installer counts them as free.
/// Everything else is on the disk already (the sync before), so a power
/// cut before this leaves an install that is reclaimed and done again, and
/// one after it a finished install that is kept. sgdisk writes both GPT
/// headers in one go; udev reads the two partitions again (`esp_dev`,
/// `root_dev`) so `lsblk` and `/dev/disk/by-partlabel` show the finished
/// names at once. Once the names are written the install is finished: what
/// udev has not read yet is a note, never an error (audit RX-IN-4).
fn finish_names<E: Exec>(
    m: &Machine<E>,
    disk: &str,
    target: &Target,
    esp_dev: &str,
    root_dev: &str,
    progress: &mut dyn FnMut(Event),
) -> Result<(), Error> {
    let (esp, root) = match target {
        Target::Disk => (1, 2),
        Target::Free { esp, root, .. } => (*esp, *root),
    };
    run(
        m,
        STEPS[11],
        "sgdisk",
        &[
            "-c",
            &format!("{esp}:{ESP_NAME}"),
            "-c",
            &format!("{root}:{ROOT_NAME}"),
            disk,
        ],
    )?;
    // The names are on the disk: the install is finished, and nothing
    // after this stops it (audit RX-IN-4). What udev has not read yet is
    // said; it reads the table again at the next boot.
    let pair = [esp_dev, root_dev];
    let unread = |why: String| {
        Event::Note(format!(
            "The partitions have their finished names on the disk, but udev has not read them yet ({why}); lsblk may show the old names until the next start"
        ))
    };
    if let Err(e) = run(
        m,
        STEPS[11],
        "udevadm",
        &["trigger", "--action=change", esp_dev, root_dev],
    ) {
        progress(unread(format!("udevadm trigger: {}", why(&e))));
        return Ok(());
    }
    match settle(
        m,
        STEPS[11],
        &|| Ok(pair.map(str::to_owned).to_vec()),
        progress,
    ) {
        Ok(false) => {}
        // `udevadm wait` sees a device initialized long ago: the names
        // themselves say whether udev read the change.
        Ok(true) => {
            let shown = run(
                m,
                STEPS[11],
                "lsblk",
                &["-n", "-P", "-o", "PATH,PARTLABEL", esp_dev, root_dev],
            )
            .map_err(|e| why(&e))
            .and_then(|out| {
                let label = |dev: &str| {
                    out.lines()
                        .map(lsblk_pairs)
                        .find(|r| r.iter().any(|(k, v)| k == "PATH" && v == dev))
                        .and_then(|r| r.into_iter().find(|(k, _)| k == "PARTLABEL"))
                        .map(|(_, v)| v)
                        .unwrap_or_default()
                };
                [(esp_dev, ESP_NAME), (root_dev, ROOT_NAME)]
                    .into_iter()
                    .map(|(dev, name)| (dev, name, label(dev)))
                    .find(|(_, name, got)| got != name)
                    .map_or(Ok(()), |(dev, name, got)| {
                        Err(format!("lsblk shows `{got}` for {dev}, not `{name}`"))
                    })
            });
            if let Err(e) = shown {
                progress(unread(e));
            }
        }
        Err(e) => progress(unread(why(&e))),
    }
    Ok(())
}

/// The new system's file systems must still be where step 4 mounted them
/// before a step writes into them: the root at `mnt`, its EFI partition at
/// `mnt/boot`. A lost mount (a USB disk that dropped out, an `umount` from
/// another console) would otherwise send pacstrap and the configuration
/// into the live system's RAM and finish an install that is not on the
/// disk. Stops the step with what is mounted instead.
fn target_mounted<E: Exec>(
    m: &Machine<E>,
    step: &'static str,
    mnt: &str,
    root: &str,
    esp: &str,
) -> Result<(), Error> {
    let list = m
        .exec
        .output("findmnt", &["-n", "-l", "-o", "TARGET,SOURCE"])
        .map_err(|e| Error::Step {
            step,
            message: format!(
                "what is mounted at {mnt} cannot be read ({e}); nothing more is written. Start the install again"
            ),
        })?;
    let boot = format!("{mnt}/boot");
    for (at, dev) in [(mnt, root), (boot.as_str(), esp)] {
        // The last mount at a place is the one in use; btrfs adds [/subvol].
        let src = list
            .lines()
            .rev()
            .filter_map(|l| l.split_once(char::is_whitespace))
            .find(|(t, _)| *t == at)
            .map(|(_, s)| s.trim());
        let ok = src.is_some_and(|s| s.split('[').next() == Some(dev));
        if !ok {
            return Err(Error::Step {
                step,
                message: format!(
                    "{at} is no longer {dev} of the new system (mounted there: {}); nothing more is written. Start the install again",
                    src.unwrap_or("nothing")
                ),
            });
        }
    }
    Ok(())
}

/// `subvolid=` out of btrfs lines: a rolled-back `@` has a new id.
pub fn unpin(fstab: &str) -> String {
    let mut out = String::new();
    for l in fstab.lines() {
        let fields: Vec<&str> = l.split_whitespace().collect();
        if fields.len() >= 4 && fields[2] == "btrfs" {
            let opts: Vec<&str> = fields[3]
                .split(',')
                .filter(|o| !o.starts_with("subvolid="))
                .collect();
            let mut f = fields.clone();
            let joined = opts.join(",");
            f[3] = &joined;
            out.push_str(&f.join("\t"));
        } else {
            out.push_str(l);
        }
        out.push('\n');
    }
    out
}

/// Limine on the new system's EFI partition (`target` is the new system's
/// root): both slots filled with the installed kernel, the standard config,
/// the EFI binary at Simurvan's path and the removable path. The firmware
/// entry is [`crate::firmware::register`]'s.
///
/// # Errors
///
/// Fails when a file is missing or the config does not check out.
pub fn install_limine<E: Exec>(
    target: &Machine<&E>,
    others: Vec<limine::Chain>,
    cmdline: &str,
) -> Result<(), simurvan_system::Error> {
    let esp = target.path(limine::ESP);
    let mut files = KernelFiles::arch_linux(None);
    if !esp.join("initramfs-linux-fallback.img").exists() {
        files.fallback_initramfs = None;
    }
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        limine::fill_slot(&esp, slot, &esp, &files)?;
    }
    let mut config = limine::standard(&files, cmdline).with_chains(others);
    if limine::place_wallpaper(target)? {
        config = config.with_look();
    }
    limine::write_config(target, &config)?;
    let efi = target.path(&limine::limine_shipped(target.arch));
    for copy in [
        limine::limine_primary(target.arch),
        limine::limine_removable(target.arch),
    ] {
        let to = esp.join(copy);
        if let Some(d) = to.parent() {
            std::fs::create_dir_all(d).map_err(|e| simurvan_system::Error::Io {
                path: d.to_owned(),
                source: e,
            })?;
        }
        std::fs::copy(&efi, &to).map_err(|e| simurvan_system::Error::Io {
            path: to.clone(),
            source: e,
        })?;
        std::fs::File::open(&to)
            .and_then(|f| f.sync_all())
            .map_err(|e| simurvan_system::Error::Io {
                path: to.clone(),
                source: e,
            })?;
    }
    Ok(())
}

/// Every boot image of the new system has the keyboard's modules (ADR
/// 0033), or the passphrase could not be typed: the install stops here, with
/// the modules named, rather than leave a disk no one can open.
fn keyboard_in_images<E: Exec>(
    m: &Machine<E>,
    env: &Env,
    keyboard: &std::collections::BTreeSet<String>,
) -> Result<(), Error> {
    if keyboard.is_empty() {
        return Ok(());
    }
    let mnt = m.path(&env.mnt);
    let builtin: String = std::fs::read_dir(mnt.join("usr/lib/modules"))
        .into_iter()
        .flatten()
        .flatten()
        .filter_map(|k| std::fs::read_to_string(k.path().join("modules.builtin")).ok())
        .collect::<Vec<_>>()
        .join("\n");
    let mut images: Vec<String> = std::fs::read_dir(mnt.join("boot"))
        .into_iter()
        .flatten()
        .flatten()
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| {
            // Arch's names (see `boot::is_kernel_file`). A fallback image
            // is built from the same MODULES without autodetect, so it can
            // only have more; Limine boots the default one first.
            n.starts_with("initramfs-")
                && simurvan_system::boot::is_kernel_file(n)
                && !n.contains("-fallback")
        })
        .collect();
    images.sort();
    if images.is_empty() {
        return Err(Error::Step {
            step: STEPS[9],
            message: "mkinitcpio wrote no boot image in /boot".into(),
        });
    }
    for img in images {
        let listing = chroot(
            m,
            env,
            STEPS[9],
            &["lsinitcpio", "-l", &format!("/boot/{img}")],
        )?;
        let missing = simurvan_system::input::not_in_image(keyboard, &listing, &builtin);
        if !missing.is_empty() {
            return Err(Error::Step {
                step: STEPS[9],
                message: format!(
                    "the boot image {img} lacks the keyboard's modules {}: the passphrase could not be typed at start. Install without encryption, or with a USB keyboard",
                    missing.join(" ")
                ),
            });
        }
    }
    Ok(())
}

/// The most memory one opening of the passphrase's key slot may take,
/// in KiB: cryptsetup's own LUKS2 default, 1 GiB.
pub const LUKS_MEMORY_MAX_KIB: u64 = 1 << 20;

/// The memory cost asked of the passphrase's argon2id key slot, in KiB:
/// [`LUKS_MEMORY_MAX_KIB`], or half of this machine's memory when that is
/// less (the most cryptsetup itself would take). Asked for, not left to
/// cryptsetup's benchmark, which sizes it by the memory free while it runs:
/// on the live system, with the medium copied to RAM and the page cache
/// full, that is far less than the installed system will have at every
/// later boot (audit IC-17). `None` when the memory cannot be read:
/// cryptsetup then decides alone.
fn luks_memory_kib<E: Exec>(m: &Machine<E>) -> Option<u64> {
    crate::preflight::mem_total(m).map(|b| (b / 1024 / 2).min(LUKS_MEMORY_MAX_KIB))
}

/// What the passphrase's key slot costs to open, as `luksDump` of `part`
/// reads after the format, for the install log: cryptsetup still lowers
/// the asked memory (`asked`, KiB) to its benchmark's time or, on a
/// machine under 4 GiB without swap, to half of the memory then free
/// (libcryptsetup `pbkdf_adjusted_phys_memory_kb`), and a weak slot is
/// then on record.
fn luks_cost_note<E: Exec>(m: &Machine<E>, part: &str, asked: Option<u64>) -> String {
    let asked_mib = asked.map_or_else(
        || "none asked: the memory could not be read".to_owned(),
        |k| format!("{} MiB asked", k / 1024),
    );
    let kdf = m
        .exec
        .output("cryptsetup", &["luksDump", "--dump-json-metadata", part])
        .ok()
        .and_then(|j| serde_json::from_str::<serde_json::Value>(&j).ok())
        .and_then(|v| {
            v.get("keyslots")?
                .as_object()?
                .values()
                .filter_map(|s| s.get("kdf"))
                .find(|k| k.get("type").and_then(|t| t.as_str()) == Some("argon2id"))
                .cloned()
        });
    let num = |k: &serde_json::Value, f: &str| k.get(f).and_then(serde_json::Value::as_u64);
    match kdf
        .as_ref()
        .and_then(|k| Some((num(k, "memory")?, num(k, "time")?, num(k, "cpus")?)))
    {
        Some((memory, time, cpus)) => {
            let lower = asked.is_some_and(|a| memory < a);
            format!(
                "encryption: the passphrase's key slot takes {} MiB, {time} passes and {cpus} threads to open (argon2id; {asked_mib}){}",
                memory / 1024,
                if lower {
                    "; cryptsetup took less, for its time limit or the free memory"
                } else {
                    ""
                }
            )
        }
        None => format!(
            "encryption: the passphrase's key slot's cost could not be read back (argon2id; {asked_mib})"
        ),
    }
}

/// How the encrypted root opens on `disk` (ADR 0032): discards pass
/// through when the disk takes them, so the SSD learns which blocks are
/// free; on a disk that does not spin, dm-crypt works inline instead of
/// through its work queues, but only when the CPU encrypts AES in hardware
/// (ADR 0309): inline, software AES runs in the submitting task and the
/// I/O completion path, which the work queues exist to spare. A disk or a
/// CPU that cannot be read is left untuned.
fn luks_tuning<E: Exec>(m: &Machine<E>, disk: &str) -> Vec<&'static str> {
    let name = disk.rsplit('/').next().unwrap_or(disk);
    let queue = m.path(&format!("/sys/block/{name}/queue"));
    let read = |f: &str| {
        std::fs::read_to_string(queue.join(f))
            .ok()
            .and_then(|s| s.trim().parse::<u64>().ok())
    };
    let mut out = Vec::new();
    if read("discard_max_bytes").is_some_and(|b| b > 0) {
        out.push("--allow-discards");
    }
    let cpuinfo = std::fs::read_to_string(m.path("/proc/cpuinfo")).unwrap_or_default();
    if read("rotational") == Some(0) && m.arch.hardware_aes(&cpuinfo) {
        out.extend(["--perf-no_read_workqueue", "--perf-no_write_workqueue"]);
    }
    out
}

/// The firmware's entry for this install (ADR 0031), made once the install
/// is checked, marked and its factory snapshot synced (audit RX-IN-3). A
/// refusal is a note, never a stop (ADR 0058): the install is whole by then
/// and only its finished names are left to write. On a disk of its own
/// the firmware starts the disk's standard path, which is Simurvan's.
/// Beside another system the firmware may pick the other system's EFI
/// partition, so the note says how to add the entry in its setup.
/// `partuuid` is the EFI partition's GUID, or why it is not known (the
/// refusal's reason).
fn boot_entry<E: Exec>(
    m: &Machine<E>,
    disk: &str,
    part: &str,
    partuuid: Result<&str, &str>,
    on_disk_before: &[String],
    target: &Target,
    progress: &mut dyn FnMut(Event),
) {
    let reg = match partuuid {
        Ok(uuid) => crate::firmware::register(m, disk, part, uuid, on_disk_before),
        Err(why) => crate::firmware::Registration {
            outcome: crate::firmware::Outcome::Refused(why.to_owned()),
            removed: Vec::new(),
            kept: Vec::new(),
        },
    };
    for n in &reg.removed {
        progress(Event::Note(format!(
            "Removed an old Simurvan boot entry (Boot{n:04X}) that pointed at a partition no longer there"
        )));
    }
    for (n, why) in &reg.kept {
        progress(Event::Note(format!(
            "Kept an old Simurvan boot entry (Boot{n:04X}): {why}. If it no longer starts anything, remove it in the firmware's setup or with `efibootmgr -b {n:04X} -B`"
        )));
    }
    let why = match reg.outcome {
        crate::firmware::Outcome::Refused(why) => why,
        crate::firmware::Outcome::NotFirst(why) => {
            progress(Event::Note(format!(
                "Simurvan's boot entry is in the firmware's list but not first ({why}), so the firmware may start another system. Move \"Simurvan\" first in the firmware's setup, or run `sudo efibootmgr --bootorder` with its number first"
            )));
            return;
        }
        crate::firmware::Outcome::Present | crate::firmware::Outcome::Created => return,
    };
    progress(Event::Note(match target {
        Target::Disk => format!(
            "The firmware kept no boot entry for Simurvan ({why}); it starts through the disk's standard path"
        ),
        Target::Free { .. } => format!(
            "The firmware kept no boot entry for Simurvan ({why}), so it may start the other system. Simurvan is installed and the other system is untouched. In the firmware's setup, remove boot entries you no longer use and add one for {} on the Simurvan EFI partition",
            limine::limine_loader_path(m.arch)
        ),
    }));
}

/// What must hold before the reboot is offered.
pub fn verify<E: Exec>(target: &Machine<&E>, mnt: &str) -> Vec<String> {
    let mut out = Vec::new();
    let esp = target.path(limine::ESP);
    match limine::read_config(target) {
        Ok(c) => out.extend(c.problems(&esp)),
        Err(e) => out.push(format!("Limine config: {e}")),
    }
    for slot in [limine::SLOT_A, limine::SLOT_B] {
        if let Err(e) = limine::slot_ok(&esp, slot) {
            out.push(e);
        }
    }
    for f in [
        limine::limine_primary(target.arch),
        limine::limine_removable(target.arch),
    ] {
        if !esp.join(&f).is_file() {
            out.push(format!("{f} is missing"));
        }
    }
    let fstab = std::fs::read_to_string(target.path("/etc/fstab")).unwrap_or_default();
    if fstab.contains("subvolid=") {
        out.push("fstab still pins a subvolume id".into());
    }
    for (sv, at) in SUBVOLUMES {
        if !fstab.lines().any(|l| {
            l.split_whitespace().nth(1) == Some(at) && l.contains(&format!("subvol=/{sv}"))
        }) && !fstab
            .lines()
            .any(|l| l.split_whitespace().nth(1) == Some(at) && l.contains(&format!("subvol={sv}")))
        {
            out.push(format!("fstab does not mount {sv} at {at}"));
        }
    }
    if !target.path("/etc/os-release").is_file() {
        out.push(format!("{mnt}/etc/os-release is missing"));
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_shown_command_masks_a_hash_and_what_follows_p() {
        assert_eq!(
            command_line("arch-chroot", &["/mnt", "usermod", "-p", "$6$a$b", "saman"]),
            "$ arch-chroot /mnt usermod -p \u{2022}\u{2022}\u{2022} saman"
        );
        assert_eq!(
            command_line("chpasswd", &["$y$j9T$x"]),
            "$ chpasswd \u{2022}\u{2022}\u{2022}"
        );
        assert_eq!(
            command_line("lsblk", &["-n", "/dev/vda"]),
            "$ lsblk -n /dev/vda"
        );
        assert_eq!(
            command_line("usermod", &["--password", "secret", "saman"]),
            "$ usermod --password \u{2022}\u{2022}\u{2022} saman"
        );
        // -p is not a password to mkdir or lsblk: the path and the
        // column list show (they were masked as one, run 47231049804).
        assert_eq!(
            command_line("mkdir", &["-p", "/mnt/home"]),
            "$ mkdir -p /mnt/home"
        );
        assert_eq!(
            command_line("lsblk", &["-n", "-l", "-p", "-o", "PATH,TYPE", "/dev/vda"]),
            "$ lsblk -n -l -p -o PATH,TYPE /dev/vda"
        );
        assert!(!showable("openssl", "$6$salt$hash"));
        assert!(!showable("bash", "user:$6$salt$hash"));
        assert!(!showable("tar", "   "));
        assert!(showable("tar", "./usr/bin/ls"));
    }

    /// The `///` block right above `fn name` in `src` (attributes between
    /// them skipped), as `cargo doc` attaches it: empty when there is none.
    fn doc_above(src: &str, name: &str) -> String {
        let lines: Vec<&str> = src.lines().collect();
        let head = [format!("fn {name}("), format!("fn {name}<")];
        let Some(at) = lines.iter().position(|l| {
            let t = l.trim_start();
            let t = t.strip_prefix("pub ").unwrap_or(t);
            head.iter().any(|h| t.starts_with(h.as_str()))
        }) else {
            return String::new();
        };
        let mut doc: Vec<&str> = lines[..at]
            .iter()
            .rev()
            .map(|l| l.trim_start())
            .skip_while(|l| l.starts_with("#[") || l.starts_with("reason =") || *l == ")]")
            .take_while(|l| l.starts_with("///"))
            .collect();
        doc.reverse();
        doc.join("\n")
    }

    /// Audit IC-14: four doc blocks headed the function after the one they
    /// describe, so `cargo doc` explained the wrong thing on functions that
    /// decide what is deleted and what is let go of.
    #[test]
    fn each_doc_block_heads_the_function_it_describes() {
        let src = include_str!("steps.rs");
        for (name, says, never) in [
            ("iso_pkg", "A package file shipped on the ISO", ""),
            (
                "installed_build",
                "has the package file",
                "A package file shipped on the ISO",
            ),
            (
                "free_space_leftovers",
                "The partitions step 1 of a free-space install removes",
                "The two partitions a free-space install just made",
            ),
            (
                "named_partitions",
                "The two partitions a free-space install just made",
                "",
            ),
            (
                "release_previous",
                "Let go of what an earlier, interrupted run",
                "",
            ),
            (
                "stop_holders",
                "Stops the LVM volumes",
                "Let go of what an earlier, interrupted run",
            ),
            ("hardware_clock", "The hardware clock's time scale", ""),
            (
                "other_systems",
                "The other systems on the machine for step 7",
                "The hardware clock's time scale",
            ),
        ] {
            let doc = doc_above(src, name);
            assert!(doc.contains(says), "{name}: {doc}");
            assert!(never.is_empty() || !doc.contains(never), "{name}: {doc}");
        }
    }

    #[test]
    fn unpins_subvolume_ids_only_on_btrfs_lines() {
        let f = "UUID=a\t/\tbtrfs\trw,noatime,compress=zstd,subvolid=256,subvol=/@\t0 0\nUUID=b\t/boot\tvfat\trw,subvolid=1\t0 2\n";
        let u = unpin(f);
        assert!(u.contains("rw,noatime,compress=zstd,subvol=/@"));
        assert!(!u.lines().next().unwrap_or("").contains("subvolid"));
        assert!(u.contains("/boot\tvfat\trw,subvolid=1"));
    }

    #[test]
    fn the_command_line_carries_every_parameter_the_state_fact_requires() {
        let words: Vec<&str> = QUIET.split_whitespace().collect();
        for p in simurvan_system::state::CMDLINE_PARAMS {
            assert!(
                words.contains(p),
                "{p} is not in the installer's command line"
            );
        }
        for c in [cmdline("r", None), cmdline("r", Some("l"))] {
            for p in [
                "fbcon=nodefer",
                "initramfs_async=0",
                "vt.default_red=26",
                "vt.default_grn=29",
                "vt.default_blu=36",
            ] {
                assert!(c.split_whitespace().any(|w| w == p), "{p} not in {c}");
            }
        }
    }

    #[test]
    fn the_boot_screen_is_only_for_a_passphrase() {
        // ADR 0180: nothing to ask, nothing drawn before the login screen.
        let plain = cmdline("r", None);
        let words: Vec<&str> = plain.split_whitespace().collect();
        assert!(words.contains(&"plymouth.enable=0"), "{plain}");
        assert!(!words.contains(&"splash"), "{plain}");
        assert!(!hooks(false).contains("plymouth"), "{}", hooks(false));
        // An encrypted root: Plymouth asks its passphrase.
        let enc = cmdline("r", Some("l"));
        let words: Vec<&str> = enc.split_whitespace().collect();
        assert!(words.contains(&"splash"), "{enc}");
        assert!(
            !words.iter().any(|w| w.starts_with("plymouth.enable")),
            "{enc}"
        );
        assert!(
            hooks(true).contains("systemd plymouth autodetect"),
            "{}",
            hooks(true)
        );
        assert!(
            hooks(true).contains("block sd-encrypt filesystems"),
            "{}",
            hooks(true)
        );
        // The passphrase is asked even when Plymouth is not drawing (ADR
        // 0180 decision 4): the `systemd` hook brings
        // systemd-ask-password-console, and a USB keyboard and the keymap
        // are in place before sd-encrypt asks.
        assert!(
            hooks(true).contains("(base systemd ")
                && hooks(true).contains("keyboard sd-vconsole block sd-encrypt"),
            "{}",
            hooks(true)
        );
        assert!(enc.contains("rd.luks.options=tries=0"), "{enc}");
        // Neither ever writes systemd's or udev's lines on the screen.
        for c in [&plain, &enc] {
            for p in [
                "quiet",
                "loglevel=3",
                "udev.log_level=3",
                "systemd.show_status=false",
                "vt.global_cursor_default=0",
            ] {
                assert!(c.split_whitespace().any(|w| w == p), "{p} not in {c}");
            }
            assert!(!c.contains("show_status=auto"), "{c}");
        }
        // Plymouth shows nothing before it asks.
        assert!(
            PLYMOUTHD_CONF.contains("\nShowDelay=30\n")
                && PLYMOUTHD_CONF.contains("\nDeviceScale=1\n")
        );
    }

    #[test]
    fn steps_are_named_in_order() {
        assert_eq!(STEPS.len(), 12);
        assert_eq!(STEPS[10], "Install Limine");
    }

    /// ADR 0051's keyring job, run by bash with stand-ins for `pacman-key`
    /// and `gpgconf` that record their arguments and do what `$KEYRING_DO`
    /// says: `ok`, `fail` (exit 2) or `hang`.
    type R = Result<(), Box<dyn std::error::Error>>;

    fn keyring_job(dir: &Path, behaviour: &str) -> R {
        let bin = dir.join("bin");
        std::fs::create_dir_all(&bin)?;
        let log = dir.join("calls");
        let fake = format!(
            "#!/bin/bash\necho \"$(basename \"$0\") $*\" >>{log}\ncase $KEYRING_DO in fail) [[ $0 == *pacman-key ]] && exit 2 ;; hang) [[ $0 == *pacman-key ]] && while :; do sleep 0.1; done ;; esac\nexit 0\n",
            log = log.display()
        );
        for b in ["pacman-key", "gpgconf"] {
            let p = bin.join(b);
            std::fs::write(&p, &fake)?;
            std::process::Command::new("chmod")
                .args(["+x", &p.to_string_lossy()])
                .status()?;
        }
        let path = format!(
            "{}:{}",
            bin.display(),
            std::env::var("PATH").unwrap_or_default()
        );
        let st = std::process::Command::new("bash")
            .args([
                "-c",
                KEYRING_START,
                "simurvan-keyring",
                &dir.join("mnt").to_string_lossy(),
                &dir.join(KEYRING_LOG).to_string_lossy(),
                &dir.join(KEYRING_STATUS).to_string_lossy(),
            ])
            .env("PATH", path)
            .env("KEYRING_DO", behaviour)
            .output()?;
        assert!(st.status.success(), "{st:?}");
        Ok(())
    }

    fn keyring_wait_for(dir: &Path, tenths: u32) -> std::io::Result<std::process::Output> {
        std::process::Command::new("bash")
            .args([
                "-c",
                KEYRING_WAIT,
                "simurvan-keyring-wait",
                &dir.join(KEYRING_STATUS).to_string_lossy(),
                &dir.join(KEYRING_LOG).to_string_lossy(),
                &tenths.to_string(),
            ])
            .output()
    }

    /// The job returns at once, makes the keyring with the new system's
    /// own directory and keyrings, stops gpg's agents there, and the wait
    /// passes once it has ended; a second wait passes at once.
    #[test]
    fn the_keyring_is_made_beside_and_waited_for() -> R {
        let t = tempfile::tempdir()?;
        keyring_job(t.path(), "ok")?;
        let w = keyring_wait_for(t.path(), 600)?;
        assert!(w.status.success(), "{w:?}");
        let calls = std::fs::read_to_string(t.path().join("calls"))?;
        let mnt = t.path().join("mnt");
        let g = format!("{}/etc/pacman.d/gnupg", mnt.display());
        assert_eq!(
            calls.lines().collect::<Vec<_>>(),
            [
                format!("pacman-key --gpgdir {g} --init"),
                format!(
                    "pacman-key --gpgdir {g} --populate-from {}/usr/share/pacman/keyrings --populate",
                    mnt.display()
                ),
                format!("gpgconf --homedir {g} --kill all"),
            ]
        );
        assert!(keyring_wait_for(t.path(), 0)?.status.success());
        Ok(())
    }

    /// A failing `pacman-key` fails the wait with its output and its code;
    /// gpg's agents are stopped all the same.
    #[test]
    fn a_failing_keyring_fails_the_wait_and_says_why() -> R {
        let t = tempfile::tempdir()?;
        keyring_job(t.path(), "fail")?;
        let w = keyring_wait_for(t.path(), 600)?;
        assert!(!w.status.success());
        let err = String::from_utf8_lossy(&w.stderr);
        assert!(err.contains("pacman-key ended with 2"), "{err}");
        let calls = std::fs::read_to_string(t.path().join("calls"))?;
        assert!(!calls.contains("--populate"), "{calls}");
        assert!(calls.contains("gpgconf"), "{calls}");
        Ok(())
    }

    /// A job that never ends: the wait stops after its time, and
    /// [`keyring_stop`] stops the job and its `pacman-key`, found by their
    /// command lines.
    #[test]
    fn a_keyring_that_never_ends_stops_the_wait_and_is_found_to_stop() -> R {
        let t = tempfile::tempdir()?;
        keyring_job(t.path(), "hang")?;
        let w = keyring_wait_for(t.path(), 3)?;
        assert!(!w.status.success());
        assert!(
            String::from_utf8_lossy(&w.stderr).contains("was not made in 0 s"),
            "{w:?}"
        );
        let mnt = t.path().join("mnt").to_string_lossy().into_owned();
        let running = |p: &str| {
            std::process::Command::new("pgrep")
                .args(["-f", p])
                .output()
                .is_ok_and(|o| o.status.success())
        };
        let job = format!("simurvan-keyring {mnt} ");
        let key = format!("pacman-key --gpgdir {mnt}/etc/pacman.d/gnupg");
        assert!(running(&job), "the job is not found by {job}");
        assert!(running(&key), "pacman-key is not found by {key}");
        let real = Machine {
            root: PathBuf::from("/"),
            exec: simurvan_system::System,
            arch: simurvan_system::Arch::X86_64,
        };
        keyring_stop(&real, &mnt);
        std::thread::sleep(std::time::Duration::from_millis(300));
        assert!(
            !running(&job) && !running(&key),
            "keyring_stop left it running"
        );
        assert!(!t.path().join(KEYRING_STATUS).exists());
        Ok(())
    }

    /// Audit IL-03: the agent gpg starts for the new keyring is stopped
    /// too. `pkill -f` matches its pattern as an extended regular
    /// expression against the whole command line, as `grep -E` does.
    #[test]
    fn keyring_stop_matches_every_gpg_process_of_the_new_keyring_and_no_other() {
        let s = crate::fake::Script::default().lenient();
        let m = Machine {
            root: PathBuf::from("/"),
            exec: s,
            arch: simurvan_system::Arch::X86_64,
        };
        keyring_stop(&m, "/mnt");
        let patterns: Vec<String> = m
            .exec
            .seen()
            .iter()
            .filter_map(|c| c.strip_prefix("pkill -f ").map(str::to_owned))
            .collect();
        let stopped = |line: &str| {
            patterns.iter().any(|p| {
                std::process::Command::new("grep")
                    .args(["-q", "-E", "--", p])
                    .stdin(std::process::Stdio::piped())
                    .spawn()
                    .and_then(|mut c| {
                        use std::io::Write;
                        c.stdin.take().map(|mut i| i.write_all(line.as_bytes()));
                        c.wait()
                    })
                    .is_ok_and(|st| st.success())
            })
        };
        for line in [
            "gpg-agent --homedir /mnt/etc/pacman.d/gnupg --use-standard-socket --daemon",
            "/usr/bin/gpg-agent --homedir /mnt/etc/pacman.d/gnupg --daemon",
            "gpg --homedir /mnt/etc/pacman.d/gnupg --batch --import",
            "gpgconf --homedir /mnt/etc/pacman.d/gnupg --kill all",
        ] {
            assert!(stopped(line), "not stopped: {line} by {patterns:?}");
        }
        for line in [
            "gpg-agent --homedir /etc/pacman.d/gnupg --daemon",
            "gpg-agent --homedir /home/saman/.gnupg --daemon",
        ] {
            assert!(!stopped(line), "stopped: {line} by {patterns:?}");
        }
    }
}

#[cfg(test)]
#[allow(
    clippy::many_single_char_names,
    reason = "t, c, m, s, r as in the other tests"
)]
#[allow(
    clippy::expect_used,
    reason = "a test fails loudly when its temp dir or fixture cannot be made"
)]
mod install_tests {
    use super::*;
    use crate::disks::tests::DUAL_BOOT_TABLE;
    use simurvan_system::Arch;

    /// Whether both commands ran and `first` came before `then` (audit
    /// IL-01). Comparing the two positions as `Option`s passes when
    /// `first` never ran, since `None < Some(_)`.
    fn in_order(first: Option<usize>, then: Option<usize>) -> bool {
        matches!((first, then), (Some(a), Some(b)) if a < b)
    }

    /// The new EFI partition's GUID in the install scripts.
    const OWN_ESP: &str = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";

    /// An `x86_64` machine at `root` whose programs `exec` plays: what every
    /// install here runs on unless a test says otherwise.
    fn x86_64_at(root: &std::path::Path, exec: Script) -> Machine<Script> {
        Machine {
            root: root.to_owned(),
            exec,
            arch: Arch::X86_64,
        }
    }

    #[test]
    fn an_image_without_the_keyboards_modules_stops_the_install() {
        let t = tempfile::tempdir().expect("temp dir");
        let boot = t.path().join("mnt/boot");
        assert!(std::fs::create_dir_all(&boot).is_ok());
        for f in [
            "initramfs-linux.img",
            "initramfs-linux-fallback.img",
            "amd-ucode.img",
        ] {
            assert!(std::fs::write(boot.join(f), "x").is_ok());
        }
        let mods: std::collections::BTreeSet<String> = ["virtio_input", "virtio_pci"]
            .iter()
            .map(|s| (*s).to_owned())
            .collect();
        let lacking = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok(
                "arch-chroot /mnt lsinitcpio -l /boot/initramfs-linux.img",
                "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_pci.ko.zst\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = keyboard_in_images(&lacking, &Env::default(), &mods);
        assert!(
            matches!(&r, Err(Error::Step { message, .. }) if message.contains("lacks the keyboard's modules virtio_input")),
            "{r:?}"
        );
        // Only the default image is read: one call, then a full one passes.
        assert_eq!(lacking.exec.seen().len(), 1);
        let full = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok(
                "arch-chroot /mnt lsinitcpio -l /boot/initramfs-linux.img",
                "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_pci.ko.zst\nusr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_input.ko.zst\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(keyboard_in_images(&full, &Env::default(), &mods).is_ok());
        // A module built into the target's kernel is never a file in it.
        let kdir = t.path().join("mnt/usr/lib/modules/6.17.9-arch1-1");
        assert!(std::fs::create_dir_all(&kdir).is_ok());
        assert!(
            std::fs::write(
                kdir.join("modules.builtin"),
                "kernel/drivers/virtio/virtio_input.ko\n"
            )
            .is_ok()
        );
        let builtin = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok(
                "arch-chroot /mnt lsinitcpio -l /boot/initramfs-linux.img",
                "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_pci.ko.zst\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(keyboard_in_images(&builtin, &Env::default(), &mods).is_ok());
    }

    #[test]
    fn the_encrypted_root_is_tuned_by_what_the_disk_is() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let disk = |name: &str, rotational: &str, discard: &str| {
            let q = t.path().join(format!("sys/block/{name}/queue"));
            assert!(std::fs::create_dir_all(&q).is_ok());
            assert!(std::fs::write(q.join("rotational"), rotational).is_ok());
            assert!(std::fs::write(q.join("discard_max_bytes"), discard).is_ok());
        };
        disk("nvme0n1", "0\n", "2199023255040\n");
        disk("sda", "1\n", "0\n");
        disk("vda", "0\n", "0\n");
        // ADR 0309: inline only with hardware AES. No CPU facts (cannot be
        // read) and a CPU without AES-NI: through the work queues.
        assert_eq!(luks_tuning(&m, "/dev/nvme0n1"), ["--allow-discards"]);
        let cpu = |flags: &str| {
            assert!(std::fs::create_dir_all(t.path().join("proc")).is_ok());
            assert!(
                std::fs::write(
                    t.path().join("proc/cpuinfo"),
                    format!("processor\t: 0\nvendor_id\t: GenuineIntel\nflags\t\t: {flags}\n")
                )
                .is_ok()
            );
        };
        cpu("fpu sse2 ssse3");
        assert_eq!(luks_tuning(&m, "/dev/nvme0n1"), ["--allow-discards"]);
        assert_eq!(luks_tuning(&m, "/dev/vda"), Vec::<&str>::new());
        cpu("fpu sse2 aes avx2");
        assert_eq!(
            luks_tuning(&m, "/dev/nvme0n1"),
            [
                "--allow-discards",
                "--perf-no_read_workqueue",
                "--perf-no_write_workqueue"
            ]
        );
        // A spinning disk without TRIM, and one that cannot be read: as is.
        assert_eq!(luks_tuning(&m, "/dev/sda"), Vec::<&str>::new());
        assert_eq!(luks_tuning(&m, "/dev/sdz"), Vec::<&str>::new());
        assert_eq!(
            luks_tuning(&m, "/dev/vda"),
            ["--perf-no_read_workqueue", "--perf-no_write_workqueue"]
        );
    }

    #[test]
    fn a_refused_boot_entry_is_a_note_alone_and_beside_another_system() {
        // No firmware variables: nothing can be read back, so it is refused.
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        boot_entry(
            &m,
            "/dev/vda",
            "1",
            Ok("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            &[],
            &Target::Disk,
            &mut |e| events.push(e),
        );
        assert!(
            events
                .iter()
                .any(|e| matches!(e, Event::Note(n) if n.contains("standard path"))),
            "{events:?}"
        );
        let beside = Target::Free {
            gap: crate::disks::Gap {
                start: 2048,
                end: 4095,
                sector: 512,
            },
            reclaim: Vec::new(),
            esp: 5,
            root: 6,
        };
        // Beside another system (audit IM-01): a note with the steps for
        // the firmware's setup, so steps 10 and 11 still finish the install.
        let mut beside_events = Vec::new();
        boot_entry(
            &m,
            "/dev/nvme0n1",
            "5",
            Ok("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            &[],
            &beside,
            &mut |e| beside_events.push(e),
        );
        assert!(
            beside_events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("other system is untouched") && n.contains("firmware's setup"))),
            "{beside_events:?}"
        );
        // No partition GUID for the EFI partition: refused, never guessed.
        let mut no_guid = Vec::new();
        boot_entry(
            &m,
            "/dev/nvme0n1",
            "5",
            Err("the EFI partition has no partition GUID"),
            &[],
            &beside,
            &mut |e| {
                no_guid.push(e);
            },
        );
        assert!(
            no_guid.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("no partition GUID") && n.contains("firmware's setup"))),
            "{no_guid:?}"
        );
    }
    /// Audit IC-12: an entry the firmware keeps but will not put first is
    /// a note that says how to put it first, never silence.
    #[test]
    fn an_entry_the_firmware_will_not_put_first_is_a_note_with_the_fix() {
        let t = tempfile::tempdir().expect("temp dir");
        let ours = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";
        crate::firmware::tests::entry(
            t.path(),
            1,
            "Simurvan",
            ours,
            "\\EFI\\simurvan\\BOOTX64.EFI",
        );
        crate::firmware::tests::order(t.path(), &[0, 1]);
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default()
                .fail("efibootmgr --quiet --bootorder", "Input/output error")
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        boot_entry(
            &m,
            "/dev/vda",
            "1",
            Ok(ours),
            &[],
            &Target::Disk,
            &mut |e| {
                events.push(e);
            },
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("not first") && n.contains("Input/output error")
                    && n.contains("efibootmgr --bootorder"))),
            "{events:?}"
        );
    }
    use crate::answers::Answers;
    use crate::fake::Script;
    use crate::plan::Plan;
    use sha2::Digest;

    fn setup(t: &Path) {
        let w = |p: &str, b: &str| {
            let p = t.join(p);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(t)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        w(
            "usr/local/share/simurvan/packages/base.txt",
            "snapper\n# c\ngreetd\nsudo\n",
        );
        for p in [
            "simurvan-keyring-20261128-1-any",
            "simurvan-snapshot-2026.11.29-1-any",
            "quickshell-0.3.2-1.2-x86_64",
            "hyprland-0.57.2-2.1-x86_64",
            "plymouth-26.134.222-3.1-x86_64",
            "greetd-0.10.3-2.1-x86_64",
            "simurvan-nvim-2026.12.18-1-x86_64",
            "yaru-icon-theme-27.04.0-1-x86_64",
            "yay-13.1.1-1-x86_64",
            "simurvan-themes-0.2.0rc1-1-x86_64",
            "simurvan-0.0.1.r1.gabc-1-x86_64",
        ] {
            w(&format!("usr/local/share/simurvan/pkgs/{p}.pkg.tar.zst"), p);
            w(
                &format!("usr/local/share/simurvan/pkgs/{p}.pkg.tar.zst.sig"),
                "sig",
            );
        }
        w("etc/pacman.d/mirrorlist", "old\n");
        w(
            "run/simurvan/medium",
            "state=good\nkey=0123456789ABCDEF0123456789ABCDEF01234567\nfiles=12\n",
        );
        // What pacstrap and mkinitcpio leave in the new system.
        w("mnt/boot/vmlinuz-linux", "kernel");
        w("mnt/boot/initramfs-linux.img", "initramfs");
        w("mnt/usr/share/limine/BOOTX64.EFI", "limine");
        w("mnt/etc/os-release", "NAME=Arch\n");
        // systemd's keymap -> layout table, live and in the new system.
        let kbd = "us  us  pc105+inet  -  terminate:ctrl_alt_bksp\nde-latin1  de  pc105  -  -\n";
        w("usr/share/systemd/kbd-model-map", kbd);
        w("mnt/usr/share/systemd/kbd-model-map", kbd);
        w("mnt/usr/share/simurvan/boot/limine.png", "png");
        // Microsoft's boot manager on a second disk, as the installer's read-only mount shows it.
        w(
            "run/simurvan/install/esp/1/EFI/Microsoft/Boot/bootmgfw.efi",
            "efi",
        );
    }

    fn confirmed() -> Option<Confirmed> {
        confirmed_with(|_| {})
    }

    fn confirmed_with(change: impl FnOnce(&mut Answers)) -> Option<Confirmed> {
        let disks = crate::disks::parse(
            r#"{"blockdevices":[{"path":"/dev/vda","type":"disk","size":42949672960,"model":"QEMU","serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#,
            None,
        )
        .ok()?;
        let a = Answers {
            disk: "/dev/vda".into(),
            username: "saman".into(),
            password: "secret".into(),
            erase: "/dev/vda".into(),
            ..Answers::default()
        };
        let mut a = a;
        change(&mut a);
        let live = crate::fake::live();
        Plan::new(&disks, a)
            .ok()?
            .confirm("/dev/vda", live.path())
            .ok()
    }

    const FSTAB: &str = "UUID=r\t/\tbtrfs\trw,subvolid=256,subvol=/@\t0 0\nUUID=r\t/home\tbtrfs\trw,subvolid=257,subvol=/@home\t0 0\nUUID=r\t/.snapshots\tbtrfs\trw,subvol=/@snapshots\t0 0\nUUID=r\t/var/log\tbtrfs\trw,subvol=/@log\t0 0\nUUID=r\t/var/cache/pacman/pkg\tbtrfs\trw,subvol=/@pkg\t0 0\nUUID=e\t/boot\tvfat\trw\t0 2\n";

    /// `findmnt`'s answer for `n` steps: the new system's root and ESP
    /// mounted where step 4 put them.
    fn mounted(mut s: Script, n: usize, root: &str, esp: &str) -> Script {
        for _ in 0..n {
            s = s.ok(
                "findmnt -n -l -o TARGET,SOURCE",
                &format!("/ airootfs\n/mnt {root}[/@]\n/mnt/boot {esp}\n"),
            );
        }
        s
    }

    fn script() -> Script {
        script_with(mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1"))
    }

    /// The lsblk call that reads a disk's identity again (audit IC-1).
    fn identity_call(path: &str) -> String {
        format!("lsblk {} {path}", crate::disks::IDENTITY.join(" "))
    }

    /// lsblk's answer for one disk's identity.
    fn identity_json(path: &str, size: u64, model: &str, serial: Option<&str>) -> String {
        let serial = serial.map_or("null".to_owned(), |s| format!("\"{s}\""));
        format!(
            r#"{{"blockdevices":[{{"path":"{path}","type":"disk","size":{size},"model":"{model}","serial":{serial},"wwn":null,"id-link":null}}]}}"#
        )
    }

    /// `/dev/nvme0n1` of the free-space fixtures answers as itself.
    fn same_nvme(s: Script) -> Script {
        s.respond(&identity_call("/dev/nvme0n1"), |_| {
            identity_json("/dev/nvme0n1", 512_110_190_592, "NVMe", Some("S"))
        })
    }

    /// The fixture's disk ([`confirmed`]) answers as itself whenever its
    /// identity is read again: the same disk, still there (audit IC-1).
    fn same_vda(s: Script) -> Script {
        s.respond(&identity_call("/dev/vda"), |_| {
            identity_json("/dev/vda", 42_949_672_960, "QEMU", None)
        })
    }

    /// The whole install's answers after the `findmnt` ones in `base`.
    fn script_with(base: Script) -> Script {
        script_with_no_disk(same_vda(base))
    }

    /// [`script_with`] without the disk's identity: `base` answers it.
    fn script_with_no_disk(base: Script) -> Script {
        base
            .ok(
                "bsdtar -xOf",
                "Server = https://archive.archlinux.org/repos/2026/11/29/$repo/os/$arch\n",
            )
            .ok(
                "lsblk -n -l -p -o PATH,TYPE /dev/vda",
                "/dev/vda disk\n/dev/vda1 part\n/dev/vda2 part\n",
            )
            .ok("genfstab", FSTAB)
            .ok("openssl passwd -6", "$6$salt$hash\n")
            .ok("blkid -s PARTUUID", "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n")
            .ok("blkid", "1234-uuid\n")
            .ok(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                r#"{"blockdevices":[
                  {"path":"/dev/vda1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee","fstype":"vfat","mountpoints":["/mnt/boot"]},
                  {"path":"/dev/vdb1","parttype":"c12a7328-f81f-11d2-ba4b-00a0c93ec93b","partuuid":"0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f","fstype":"vfat","mountpoints":[null]}]}"#,
            )
            .ok(
                "efibootmgr",
                "BootOrder: 0001\nBoot0001* UEFI QEMU HARDDISK\n",
            )
            .lenient()
    }

    #[test]
    fn wifi_joined_on_the_iso_becomes_networkmanager_keyfiles() {
        let t = tempfile::tempdir().expect("temp dir");
        let d = t.path();
        let w = |f: &str, v: &str| assert!(std::fs::write(d.join(f), v).is_ok());
        w("Home.psk", "[Security]\nPassphrase=correct horse\n");
        w(
            "=436166c3a9.psk",
            "[Security]\nPreSharedKey=00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\n[Settings]\nHidden=true\n",
        );
        w("Free.open", "");
        w("Work.8021x", "[Security]\nEAP-Method=PEAP\n");
        w("=ff.psk", "[Security]\nPassphrase=x\n");
        let p = wifi_profiles(d);
        let names: Vec<&str> = p.iter().map(|(f, _)| f.as_str()).collect();
        assert_eq!(
            names,
            vec![
                "Café.nmconnection",
                "Free.nmconnection",
                "Home.nmconnection"
            ]
        );
        let home = &p[2].1;
        assert!(
            home.contains("ssid=Home\n") && home.contains("key-mgmt=wpa-psk\npsk=correct horse\n")
        );
        assert!(p[0].1.contains("hidden=true") && p[0].1.contains("psk=0011"));
        assert!(!p[1].1.contains("wifi-security"));
        assert_eq!(wifi_profiles(&d.join("none")), Vec::new());
    }

    /// Audit RX-IN-11: a network iwd knows twice (open and with a
    /// passphrase, or by its `=hex` name and its plain one) is one keyfile,
    /// the one with the passphrase, whatever order the names sort in.
    #[test]
    fn a_network_known_twice_is_one_profile_with_its_passphrase() {
        let t = tempfile::tempdir().expect("temp dir");
        let d = t.path();
        let w = |f: &str, v: &str| assert!(std::fs::write(d.join(f), v).is_ok());
        w("Home.open", "");
        w("Home.psk", "[Security]\nPassphrase=correct horse\n");
        // "Cafe" as iwd's =hex name (sorts first) with a passphrase, and
        // its plain name open.
        w("=43616665.psk", "[Security]\nPassphrase=latte art\n");
        w("Cafe.open", "");
        let p = wifi_profiles(d);
        let names: Vec<&str> = p.iter().map(|(f, _)| f.as_str()).collect();
        assert_eq!(names, ["Cafe.nmconnection", "Home.nmconnection"], "{p:?}");
        assert!(p[0].1.contains("psk=latte art\n"), "{}", p[0].1);
        assert!(p[1].1.contains("psk=correct horse\n"), "{}", p[1].1);
    }

    /// Audit IM-06: the passphrase iwd keeps (in its escaping, trailing
    /// blanks kept) reaches `NetworkManager`'s keyfile as the same
    /// passphrase, in the keyfile's escaping.
    #[test]
    fn a_passphrase_reaches_networkmanager_as_iwd_kept_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let d = t.path();
        let w = |f: &str, v: &str| assert!(std::fs::write(d.join(f), v).is_ok());
        w("Back.psk", "[Security]\nPassphrase=\\sab\\\\cdefgh\n");
        w("Trail.psk", "[Security]\nPassphrase=pass word \n");
        let p = wifi_profiles(d);
        let psk = |i: usize| {
            p[i].1
                .lines()
                .find_map(|l| l.strip_prefix("psk="))
                .map(str::to_owned)
        };
        assert_eq!(psk(0).as_deref(), Some("\\sab\\\\cdefgh"), "{p:?}");
        assert_eq!(psk(1).as_deref(), Some("pass word\\s"), "{p:?}");
    }

    /// Audit IL-05: a network name that `GKeyFile` would read differently
    /// (`\`, a blank at either end, `;`) is written as the SSID's bytes,
    /// and its `id=` escaped.
    #[test]
    fn a_network_name_networkmanager_would_misread_is_written_as_bytes() {
        let t = tempfile::tempdir().expect("temp dir");
        let d = t.path();
        let w = |f: &str| assert!(std::fs::write(d.join(f), "").is_ok());
        w("=5c2061.open"); // "\ a"
        w("=206120.open"); // " a "
        w("=613b62.open"); // "a;b"
        w("Plain Name.open");
        let p = wifi_profiles(d);
        let field = |name: &str, key: &str| {
            p.iter()
                .find(|(f, _)| f == &format!("{name}.nmconnection"))
                .and_then(|(_, text)| {
                    text.lines()
                        .find_map(|l| l.strip_prefix(&format!("{key}=")))
                        .map(str::to_owned)
                })
        };
        assert_eq!(field("\\ a", "ssid").as_deref(), Some("92;32;97;"), "{p:?}");
        assert_eq!(field("\\ a", "id").as_deref(), Some("\\\\ a"), "{p:?}");
        assert_eq!(field(" a ", "ssid").as_deref(), Some("32;97;32;"), "{p:?}");
        assert_eq!(field(" a ", "id").as_deref(), Some("\\sa\\s"), "{p:?}");
        assert_eq!(field("a;b", "ssid").as_deref(), Some("97;59;98;"), "{p:?}");
        assert_eq!(
            field("Plain Name", "ssid").as_deref(),
            Some("Plain Name"),
            "{p:?}"
        );
    }

    #[test]
    fn recovery_keys_are_eight_groups_of_six_digits_and_differ() {
        let a = new_recovery_key().unwrap_or_default();
        let b = new_recovery_key().unwrap_or_default();
        assert_eq!(a.len(), 55);
        assert_ne!(a, b);
        assert!(
            a.split('-')
                .all(|g| g.len() == 6 && g.bytes().all(|x| x.is_ascii_digit()))
        );
    }

    #[test]
    fn old_volumes_on_the_disk_are_stopped_innermost_first() {
        let list = "disk /dev/vdb\npart /dev/vdb1\ncrypt /dev/mapper/old\nlvm /dev/mapper/vg-root\nlvm /dev/mapper/vg-swap\n";
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok("lsblk -l -n -p -o TYPE,PATH /dev/vdb", list)
                .ok("dmsetup remove --retry /dev/mapper/vg-swap", "")
                .ok("dmsetup remove --retry /dev/mapper/vg-root", "")
                .ok("cryptsetup close /dev/mapper/old", "")
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "disk /dev/vdb\npart /dev/vdb1\n",
                ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(stop_holders(&m, "/dev/vdb").is_ok());
        assert!(m.exec.calls.borrow().is_empty());
        // One that stays: the install stops, naming it.
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\nraid1 /dev/md0\n",
                )
                .ok("mdadm --stop /dev/md0", "")
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\nraid1 /dev/md0\n",
                ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(stop_holders(&m, "/dev/vdb").is_err_and(|e| {
            e.to_string()
                .contains("still active on /dev/vdb: raid1 /dev/md0")
        }));
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\nraid1 /dev/md0\n",
                )
                .fail("mdadm --stop /dev/md0", "busy"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(
            stop_holders(&m, "/dev/vdb")
                .is_err_and(|e| e.to_string().contains("could not stop /dev/md0"))
        );
    }

    /// Audit IL-07: lsblk failing (a disk that dropped off the bus) is
    /// not an empty list: the erase stops instead of passing its checks.
    #[test]
    fn a_failing_lsblk_stops_the_holders_check_instead_of_passing_it() {
        let gone = "lsblk: /dev/vdb: not a block device";
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default().fail("lsblk -l -n -p -o TYPE,PATH /dev/vdb", gone),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(
            stop_holders(&m, "/dev/vdb")
                .is_err_and(|e| e.to_string().contains("not a block device"))
        );
        // The check afterwards too.
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\nraid1 /dev/md0\n",
                )
                .ok("mdadm --stop /dev/md0", "")
                .fail("lsblk -l -n -p -o TYPE,PATH /dev/vdb", gone),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(
            stop_holders(&m, "/dev/vdb")
                .is_err_and(|e| e.to_string().contains("not a block device"))
        );
    }

    /// Audit IL-08: a plain device-mapper mapping or a multipath map on
    /// the disk keeps it open like LVM does, and is stopped the same way.
    #[test]
    fn plain_device_mapper_and_multipath_holders_are_stopped_too() {
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "disk /dev/vdb\npart /dev/vdb1\ndm /dev/mapper/plain\nmpath /dev/mapper/mpatha\n",
                )
                .ok("dmsetup remove --retry /dev/mapper/mpatha", "")
                .ok("dmsetup remove --retry /dev/mapper/plain", "")
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "disk /dev/vdb\npart /dev/vdb1\n",
                ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = stop_holders(&m, "/dev/vdb");
        assert!(r.is_ok(), "{r:?} {:?}", m.exec.seen());
        assert!(m.exec.calls.borrow().is_empty(), "{:?}", m.exec.seen());
        // One that stays is named.
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\ndm /dev/mapper/plain\n",
                )
                .ok("dmsetup remove --retry /dev/mapper/plain", "")
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\ndm /dev/mapper/plain\n",
                ),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(stop_holders(&m, "/dev/vdb").is_err_and(|e| {
            e.to_string()
                .contains("still active on /dev/vdb: dm /dev/mapper/plain")
        }));
        // An md array lsblk names by a level other than raid* (linear) is
        // an array still: stopped with mdadm, not dmsetup.
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default()
                .ok(
                    "lsblk -l -n -p -o TYPE,PATH /dev/vdb",
                    "part /dev/vdb1\nlinear /dev/md0\n",
                )
                .ok("mdadm --stop /dev/md0", "")
                .ok("lsblk -l -n -p -o TYPE,PATH /dev/vdb", "part /dev/vdb1\n"),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = stop_holders(&m, "/dev/vdb");
        assert!(r.is_ok(), "{r:?} {:?}", m.exec.seen());
        assert!(m.exec.calls.borrow().is_empty(), "{:?}", m.exec.seen());
    }

    /// Audit IL-10: of two builds on the medium the newer one, by
    /// pacman's own version order, not the one whose name sorts last.
    #[test]
    fn of_two_builds_on_the_medium_the_newer_version_is_taken() {
        let t = tempfile::tempdir().expect("temp dir");
        let dir = t.path().join("usr/local/share/simurvan/pkgs");
        std::fs::create_dir_all(&dir).expect("pkgs");
        for f in [
            "simurvan-0.9.0-1-x86_64.pkg.tar.zst",
            "simurvan-0.10.0-1-x86_64.pkg.tar.zst",
            "simurvan-0.10.0-1-x86_64.pkg.tar.zst.sig",
            "simurvan-keyring-20261128-1-any.pkg.tar.zst",
        ] {
            std::fs::write(dir.join(f), f).expect("pkg");
        }
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().ok("vercmp 0.9.0-1 0.10.0-1", "-1\n"),
            arch: simurvan_system::Arch::X86_64,
        };
        let p = iso_pkg(&m, &Env::default(), STEPS[9], "simurvan-");
        assert_eq!(
            p.as_ref()
                .ok()
                .and_then(|p| p.file_name())
                .and_then(|n| n.to_str()),
            Some("simurvan-0.10.0-1-x86_64.pkg.tar.zst"),
            "{p:?}"
        );
        // A comparison that cannot be made is a stop naming both, never a guess.
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default().fail("vercmp", "vercmp: not found"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(
            iso_pkg(&m, &Env::default(), STEPS[9], "simurvan-").is_err_and(|e| {
                let e = e.to_string();
                e.contains("simurvan-0.9.0-1") && e.contains("simurvan-0.10.0-1")
            })
        );
    }

    /// Audit RX-IN-5: the snapshot package missing from the medium stops
    /// step 0, which reads it, and the step it names is that one.
    #[test]
    fn a_package_missing_from_the_medium_stops_the_step_that_needs_it() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let pkgs = t.path().join("usr/local/share/simurvan/pkgs");
        for e in std::fs::read_dir(&pkgs)
            .expect("pkgs")
            .filter_map(Result::ok)
        {
            if e.file_name()
                .to_string_lossy()
                .starts_with("simurvan-snapshot-")
            {
                std::fs::remove_file(e.path()).expect("remove");
            }
        }
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[0]
                && message == "the simurvan-snapshot-… package is missing from this ISO"),
            "{r:?}"
        );
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("wipefs")));
    }

    #[test]
    fn the_live_shutdown_ramfs_list_is_put_back_after_the_install_whatever_its_result() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let p = t.path().join("run/initramfs/mkinitcpio-shutdown.conf");
        let d = p.parent().expect("parent dir");
        assert!(std::fs::create_dir_all(d).is_ok());
        assert!(std::fs::write(&p, "HOOKS=(sd-shutdown)\n").is_ok());
        let append = || {
            let _ = std::fs::write(&p, "HOOKS=(sd-shutdown)\nHOOKS+=(plymouth-shutdown)\n");
        };
        let ok: Result<(), ()> = keeping_live_shutdown_conf(&m, || {
            append();
            Ok(())
        });
        assert!(ok.is_ok());
        assert_eq!(
            std::fs::read_to_string(&p).ok().as_deref(),
            Some("HOOKS=(sd-shutdown)\n")
        );
        let err: Result<(), ()> = keeping_live_shutdown_conf(&m, || {
            append();
            Err(())
        });
        assert!(err.is_err());
        assert_eq!(
            std::fs::read_to_string(&p).ok().as_deref(),
            Some("HOOKS=(sd-shutdown)\n")
        );
        // No list before (not a live system): nothing is created.
        assert!(std::fs::remove_file(&p).is_ok());
        keeping_live_shutdown_conf(&m, || ());
        assert!(!p.exists());
    }

    #[test]
    fn no_disk_is_touched_unless_the_medium_proved_itself() {
        for state in [
            Some("state=checking\ndone=1\ntotal=9\n"),
            Some("state=bad\nfile=arch/x86_64/airootfs.sfs\ndetail=is not as built\n"),
            Some("state=unavailable\ndetail=no medium\n"),
            None,
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            setup(t.path());
            let v = t.path().join("run/simurvan/medium");
            match state {
                Some(s) => assert!(std::fs::write(&v, s).is_ok()),
                None => assert!(std::fs::remove_file(&v).is_ok()),
            }
            let c = confirmed().expect("fixture plan");
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default(),
                arch: simurvan_system::Arch::X86_64,
            };
            let r = install(&m, &Env::default(), &c, &mut |_| {});
            assert!(matches!(r, Err(Error::Preflight(_))), "{state:?}: {r:?}");
            assert!(m.exec.seen().is_empty(), "{state:?}: {:?}", m.exec.seen());
        }
    }

    #[test]
    fn a_keyboard_without_a_graphical_layout_touches_no_disk() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed_with(|a| a.keymap = "fr".into()).expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Preflight(w)) if w.starts_with("keyboard fr:")),
            "{r:?}"
        );
        assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        // A keyboard the table knows installs with its own layout.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed_with(|a| a.keymap = "de-latin1".into()).expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let lua = std::fs::read_to_string(t.path().join("mnt/etc/simurvan/keyboard.lua"))
            .unwrap_or_default();
        // ADR 0078: installed in UTC, German alone, nothing to switch to.
        assert!(lua.contains("kb_layout = \"de\","), "{lua}");
        assert!(lua.contains("kb_options = \"\","), "{lua}");
    }

    /// Audit IC-4 (ADR 0098): the new root records its own EFI partition's
    /// PARTUUID, which the repair pairs it by; with no GUID to read,
    /// nothing is recorded (never a guess).
    #[test]
    fn the_root_records_its_own_efi_partition() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        assert_eq!(
            std::fs::read_to_string(t.path().join("mnt/etc/simurvan/esp")).ok(),
            Some("aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n".to_owned())
        );
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: script_with(mounted(
                Script::default().fail("blkid -s PARTUUID", "blkid: no PARTUUID"),
                7,
                "/dev/vda2",
                "/dev/vda1",
            )),
            arch: simurvan_system::Arch::X86_64,
        };
        let _ = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            m.exec
                .seen()
                .iter()
                .any(|c| c.starts_with("blkid -s PARTUUID")),
            "{:?}",
            m.exec.seen()
        );
        assert!(!t.path().join("mnt/etc/simurvan/esp").exists());
    }

    #[test]
    fn persian_follows_the_keyboard_only_in_tehrans_time_zone() {
        // ADR 0078: the same German keyboard, installed in Tehran's time
        // zone, then in Berlin's.
        for (zone, layout, options) in [
            ("Asia/Tehran", "de,ir", "grp:alt_shift_toggle"),
            ("Europe/Berlin", "de", ""),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            setup(t.path());
            let c = confirmed_with(|a| {
                a.keymap = "de-latin1".into();
                a.timezone = zone.into();
            })
            .expect("fixture plan");
            let m = Machine {
                root: t.path().to_owned(),
                exec: script(),
                arch: simurvan_system::Arch::X86_64,
            };
            let r = install(&m, &Env::default(), &c, &mut |_| {});
            assert!(r.is_ok(), "{zone}: {r:?}");
            let lua = std::fs::read_to_string(t.path().join("mnt/etc/simurvan/keyboard.lua"))
                .unwrap_or_default();
            assert!(
                lua.contains(&format!("kb_layout = \"{layout}\",")),
                "{zone}: {lua}"
            );
            assert!(
                lua.contains(&format!("kb_options = \"{options}\",")),
                "{zone}: {lua}"
            );
        }
    }

    #[test]
    fn a_stop_in_the_hardware_report_touches_no_disk() {
        for (report, why) in [
            (
                "stop\tsecure boot\ton\tturn Secure Boot off\n",
                "secure boot: on. turn Secure Boot off",
            ),
            (
                "ok\tfirmware\tUEFI\nstop\tdisk /dev/vda\tthe disk reports that it is failing\tinstall to another disk\n",
                "disk /dev/vda: the disk reports that it is failing",
            ),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            setup(t.path());
            assert!(std::fs::write(t.path().join("run/simurvan/hardware.txt"), report).is_ok());
            let c = confirmed().expect("fixture plan");
            let m = Machine {
                root: t.path().to_owned(),
                exec: Script::default(),
                arch: simurvan_system::Arch::X86_64,
            };
            let r = install(&m, &Env::default(), &c, &mut |_| {});
            assert!(
                matches!(&r, Err(Error::Preflight(w)) if w.starts_with(why)),
                "{report}: {r:?}"
            );
            assert!(m.exec.seen().is_empty(), "{:?}", m.exec.seen());
        }
        // Another disk's failure does not stop an install to this one.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let other = "stop\tdisk /dev/sdb\tfailing\tanother disk\n";
        assert!(std::fs::write(t.path().join("run/simurvan/hardware.txt"), other).is_ok());
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let c = confirmed().expect("fixture plan");
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let rec = std::fs::read_to_string(t.path().join("mnt/var/log/simurvan/hardware.txt"))
            .unwrap_or_default();
        assert!(rec.ends_with(other), "{rec}");
    }

    /// Audit IC-9: the password's hash went on `usermod -p`'s command
    /// line, which `/proc/PID/cmdline` shows every process while it runs.
    /// It now reaches `chpasswd -e` on standard input alone.
    #[test]
    fn the_password_hash_is_never_on_a_command_line() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        assert!(
            !seen.iter().any(|c| c.contains("$6$")),
            "the hash reached a command line: {seen:?}"
        );
        assert_eq!(
            m.exec.fed(),
            vec![(
                "arch-chroot /mnt chpasswd -e".to_owned(),
                "saman:$6$salt$hash\n".to_owned()
            )]
        );
    }

    /// Audit IC-10: the scratch space the LUKS passphrase, the recovery
    /// key and the password pass through is root's alone, under /run,
    /// never under world-writable /tmp.
    #[test]
    fn the_scratch_space_is_roots_alone_under_run() {
        use std::os::unix::fs::PermissionsExt as _;
        assert_eq!(Env::default().work, Path::new("/run/simurvan/install"));
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let mode = std::fs::metadata(t.path().join("run/simurvan/install"))
            .map(|md| md.permissions().mode() & 0o7777);
        assert_eq!(mode.ok(), Some(0o700));
    }

    /// ADR 0027 decision 3: with the image on the medium nothing is
    /// downloaded; the root and `/boot` are unpacked, the shared files
    /// copied from the live system and checked, and the machine's own
    /// keyring and machine id made.
    #[test]
    fn with_the_image_nothing_is_downloaded() {
        image_install(false);
    }

    /// ADR 0039: the shared files come from the live root image mounted
    /// again with a decompressor per processor, unmounted after; the files
    /// are only there in this test, so the install finishes only if they
    /// were read from it.
    #[test]
    fn the_shared_files_are_read_from_a_view_of_the_live_image_of_its_own() {
        let seen = image_install(true);
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let mount = pos("mount -t squashfs -o ro,loop,threads=percpu ");
        assert!(mount.is_some(), "{seen:?}");
        assert!(seen.iter().any(|c| c.starts_with("mount -t squashfs")
            && c.ends_with(
                "/run/archiso/bootmnt/arch/x86_64/airootfs.sfs /run/simurvan/install/live-root"
            )));
        let unmount = seen
            .iter()
            .rposition(|c| c == "umount /run/simurvan/install/live-root");
        assert!(unmount > mount, "{seen:?}");
        assert!(
            unmount
                < seen.iter().position(
                    |c| c.contains("simurvan-keyring /mnt /run/simurvan/install/keyring.log")
                ),
            "{seen:?}"
        );
    }

    /// ADR 0089: a live root that stands on the block image (its layer
    /// lacks the shared files) is never mounted again for them; they are
    /// read from the live root, which shows the image's, and checked.
    #[test]
    fn the_shared_files_are_read_from_the_live_root_when_it_stands_on_the_image() {
        let seen = image_install_on(false, true);
        assert!(
            !seen.iter().any(|c| c.starts_with("mount -t squashfs")),
            "{seen:?}"
        );
    }

    /// Audit IC-11: the bar for the files copied from the live system
    /// moved only once tar had unpacked the whole root archive, so it stood
    /// still for most of step 6 and then jumped. The copy here is done
    /// while tar still runs (its file list comes after); the bar has moved
    /// by the time the next archive starts.
    #[test]
    fn the_copy_moves_the_bar_while_tar_still_unpacks() {
        use std::cell::{Cell, RefCell};
        use std::rc::Rc;
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        image_medium(t.path(), false, false);
        let copied = t.path().join("mnt/usr/lib/firmware/a.bin");
        let events: Rc<RefCell<Vec<Event>>> = Rc::default();
        let moved_before_boot = Rc::new(Cell::new(None));
        let (seen_events, moved) = (Rc::clone(&events), Rc::clone(&moved_before_boot));
        let exec = script()
            .ok(
                "gpgv",
                "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n",
            )
            // The root archive: tar lists its files once the copy beside it
            // is done, as a long unpack does while it runs.
            .respond(
                "bash -o pipefail -c zstd -dc --long=27 -- \"$1\" | tar -xvpf",
                move |_| {
                    let done = || std::fs::metadata(&copied).is_ok_and(|m| m.len() == 20000);
                    for _ in 0..1000 {
                        if done() {
                            break;
                        }
                        std::thread::sleep(std::time::Duration::from_millis(10));
                    }
                    // The copying thread reports a file just after writing it.
                    std::thread::sleep(std::time::Duration::from_millis(300));
                    "./etc/\n./etc/hostname\n./usr/\n".to_owned()
                },
            )
            .respond(
                "bash -o pipefail -c zstd -dc --long=27 -- \"$1\" | tar -xvf",
                move |_| {
                    let n = seen_events
                        .borrow()
                        .iter()
                        .filter(|e| matches!(e, Event::Progress(..)))
                        .count();
                    moved.set(Some(n));
                    String::new()
                },
            );
        let m = Machine {
            root: t.path().to_owned(),
            exec,
            arch: simurvan_system::Arch::X86_64,
        };
        let c = confirmed().expect("fixture plan");
        let r = install(&m, &Env::default(), &c, &mut |e| {
            events.borrow_mut().push(e);
        });
        assert!(r.is_ok(), "{r:?}");
        assert!(
            moved_before_boot.get().is_some_and(|n| n > 0),
            "progress events before /boot was unpacked: {:?}",
            moved_before_boot.get()
        );
        assert!(
            events.borrow().contains(&Event::Progress(20000, 20000)),
            "{:?}",
            events.borrow()
        );
    }

    /// An install from the image on the medium; with `view`, the shared
    /// file is only in the live image's own mount. The commands run.
    fn image_install(view: bool) -> Vec<String> {
        image_install_on(view, false)
    }

    /// A medium under `root` that carries the system image, its shared
    /// file (20000 bytes at `usr/lib/firmware/a.bin`, in the live root, or
    /// with `view` only in the live image's own mount) and a manifest that
    /// checks out; with `layered`, the live root stands on the block image
    /// (ADR 0089). Returns the shared file's bytes.
    fn image_medium(root: &Path, view: bool, layered: bool) -> Vec<u8> {
        let fw = vec![3u8; 20000];
        let live_fw = root.join(if view {
            "run/simurvan/install/live-root/usr/lib/firmware/a.bin"
        } else {
            "usr/lib/firmware/a.bin"
        });
        assert!(std::fs::create_dir_all(live_fw.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(&live_fw, &fw).is_ok());
        let md = std::fs::metadata(&live_fw);
        let (uid, gid) = md.as_ref().map_or((0, 0), |m| {
            use std::os::unix::fs::MetadataExt;
            (m.uid(), m.gid())
        });
        let mnt = root.join("run/archiso/bootmnt");
        let put = |rel: &str, b: &[u8]| {
            let p = mnt.join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&mnt)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        put("simurvan/image/root.tar.zst", b"root");
        put("simurvan/image/boot.tar.zst", b"boot");
        let shared = crate::image::Shared {
            sha256: sha2::Sha256::digest(&fw).into(),
            mode: 0o644,
            uid,
            gid,
            size: 20000,
            mtime: 1_790_247_835,
            mtime_nsec: 0,
            path: "usr/lib/firmware/a.bin".into(),
        };
        put(
            "simurvan/image/shared.list",
            crate::image::Shared::render_list(std::slice::from_ref(&shared)).as_bytes(),
        );
        put("arch/x86_64/airootfs.sfs", b"sfs");
        if layered {
            put(
                &crate::medium::live_layer(simurvan_system::Arch::X86_64),
                b"simurvan/image/root.btrfs @\n",
            );
        }
        let manifest =
            crate::medium::write_manifest(simurvan_system::Arch::X86_64, &mnt).unwrap_or_default();
        put("simurvan/medium.sha256", manifest.as_bytes());
        put("simurvan/medium.sha256.sig", b"sig");
        let key = root.join("usr/local/share/simurvan/medium/key.gpg");
        assert!(std::fs::create_dir_all(key.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(&key, b"key").is_ok());
        fw
    }

    /// [`image_install`]; with `layered`, the medium says the live root
    /// stands on the block image (ADR 0089).
    #[allow(clippy::too_many_lines, reason = "one install, set up and checked")]
    fn image_install_on(view: bool, layered: bool) -> Vec<String> {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let fw = image_medium(t.path(), view, layered);
        let c = confirmed().expect("fixture plan");
        let mut exec = script().ok(
            "gpgv",
            "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n",
        );
        if view {
            exec = exec.ok(
                "findmnt -n -o FSTYPE --mountpoint /run/simurvan/install/live-root",
                "squashfs\n",
            );
        }
        let m = Machine {
            root: t.path().to_owned(),
            exec,
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        for never in [
            "pacstrap",
            "pacman -Syy",
            "bash /usr/local/share/simurvan/packaging/pacman-fetch.sh",
        ] {
            assert!(
                !seen.iter().any(|c| c.starts_with(never)),
                "{never}: {seen:?}"
            );
        }
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(
            pos("bash -o pipefail -c zstd -dc --long=27").is_some(),
            "{seen:?}"
        );
        assert!(
            seen.iter().any(|c| c.contains("root.tar.zst /mnt")),
            "{seen:?}"
        );
        assert!(
            seen.iter().any(|c| c.contains("boot.tar.zst /mnt/boot")),
            "{seen:?}"
        );
        // ADR 0051: the keyring is begun beside the next steps, after the
        // unpack, and waited for after the boot images, before step 10;
        // nothing makes it in the chroot any more.
        let at = |p: &str| seen.iter().position(|c| c.contains(p));
        let begun = at("simurvan-keyring /mnt /run/simurvan/install/keyring.log");
        let waited = seen.iter().rposition(|c| {
            c.contains("simurvan-keyring-wait /run/simurvan/install/keyring.status")
        });
        assert!(in_order(at("root.tar.zst /mnt"), begun), "{seen:?}");
        assert!(
            in_order(pos("arch-chroot /mnt mkinitcpio -P"), waited),
            "{seen:?}"
        );
        assert!(
            !seen
                .iter()
                .any(|c| c.contains("arch-chroot /mnt pacman-key"))
        );
        // ADR 0051: btrfs writes the image at zstd level 1, then goes back to
        // the system's level before genfstab copies the options.
        assert!(
            seen.iter()
                .any(|c| c.starts_with("mount -t btrfs -o subvol=@,compress=zstd:1,noatime "))
        );
        assert!(in_order(
            at("root.tar.zst /mnt"),
            pos("mount -o remount,compress=zstd /mnt")
        ));
        assert!(in_order(
            pos("mount -o remount,compress=zstd /mnt"),
            pos("genfstab")
        ));
        assert!(in_order(
            pos("arch-chroot /mnt systemd-machine-id-setup"),
            pos("genfstab")
        ));
        assert_eq!(
            std::fs::read(t.path().join("mnt/usr/lib/firmware/a.bin")).unwrap_or_default(),
            fw
        );
        // The time the list carries (the image's package's), not the live
        // file's (ADR 0049: `pacman -Qkk` checks it in step 9).
        assert_eq!(
            std::fs::metadata(t.path().join("mnt/usr/lib/firmware/a.bin"))
                .ok()
                .map(|m| {
                    use std::os::unix::fs::MetadataExt;
                    (m.mtime(), m.mtime_nsec())
                }),
            Some((1_790_247_835, 0))
        );
        assert!(
            events
                .iter()
                .any(|e| matches!(e, Event::Note(n) if n.contains("1 files (0 MiB) copied"))),
            "{events:?}"
        );
        // ADR 0042 H2a: the record is there, from the image, and this
        // machine (no recorded hardware) gets nothing beyond the base set.
        let rec = std::fs::read_to_string(t.path().join("mnt/var/lib/simurvan/hardware-plan.json"))
            .unwrap_or_default();
        let v: serde_json::Value = serde_json::from_str(&rec).unwrap_or_default();
        assert_eq!(v["source"], "image", "{rec}");
        assert_eq!(v["packages"].as_array().map(Vec::len), Some(0), "{rec}");
        assert!(
            !seen.iter().any(|c| c.starts_with("pacman -Sp")),
            "{seen:?}"
        );
        seen
    }

    /// How the block image is on the medium for [`block_install`].
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    enum Block {
        /// As built, in the manifest: written.
        Good,
        /// Changed after the manifest was made.
        Changed,
        /// On the medium but not in the manifest.
        Unlisted,
        /// Written, but `btrfstune` fails.
        TuneFails,
        /// Written and tuned, but udev still gives the image's UUID.
        StaleUdev,
        /// Another disk took the confirmed disk's name after step 1: the
        /// identity read again before the write is not the confirmed one.
        Swapped,
    }

    /// The image's own file system UUID in [`block_install`].
    const IMAGE_FS: [u8; 16] = [0x42; 16];

    /// An install from a medium carrying the block image (ADR 0088) as
    /// `case` says, the root partition `/dev/vda2` a file of 4 MiB. The
    /// commands run, the events, and the partition's bytes after.
    #[allow(clippy::too_many_lines, reason = "one install, set up and checked")]
    fn block_install(case: Block) -> (Vec<String>, Vec<Event>, Vec<u8>, Vec<u8>) {
        use crate::block_image::fixture;
        use std::cell::RefCell;
        use std::rc::Rc;
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let mnt = t.path().join("run/archiso/bootmnt");
        let put = |rel: &str, b: &[u8]| {
            let p = mnt.join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&mnt)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        put("simurvan/image/root.tar.zst", b"root");
        put("simurvan/image/boot.tar.zst", b"boot");
        put(
            "simurvan/image/shared.list",
            crate::image::Shared::render_list(&[]).as_bytes(),
        );
        put("arch/x86_64/airootfs.sfs", b"sfs");
        let img = fixture::image(&mnt.join("simurvan/image"), 0x1_0000 + 16 * 4096, IMAGE_FS);
        let image = std::fs::read(&img).unwrap_or_default();
        if case == Block::Unlisted {
            assert!(std::fs::rename(&img, t.path().join("aside")).is_ok());
        }
        let manifest =
            crate::medium::write_manifest(simurvan_system::Arch::X86_64, &mnt).unwrap_or_default();
        if case == Block::Unlisted {
            assert!(std::fs::rename(t.path().join("aside"), &img).is_ok());
        }
        if case == Block::Changed {
            let mut b = image.clone();
            b[100] ^= 1;
            assert!(std::fs::write(&img, b).is_ok());
        }
        put("simurvan/medium.sha256", manifest.as_bytes());
        put("simurvan/medium.sha256.sig", b"sig");
        let key = t.path().join("usr/local/share/simurvan/medium/key.gpg");
        assert!(std::fs::create_dir_all(key.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&key, b"key").is_ok());
        let dev = t.path().join("dev/vda2");
        assert!(std::fs::create_dir_all(dev.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&dev, vec![0xeeu8; 4 << 20]).is_ok());
        let c = confirmed().expect("fixture plan");
        let tuned = Rc::new(RefCell::new(String::new()));
        let (tuned_w, tuned_r, dev_w) = (tuned.clone(), tuned.clone(), dev.clone());
        // Swapped: the disk is itself at step 1, another one from then on
        // (this responder comes before script()'s own for the same call).
        let base = if case == Block::Swapped {
            let reads = std::cell::Cell::new(0);
            Script::default().respond(&identity_call("/dev/vda"), move |_| {
                reads.set(reads.get() + 1);
                if reads.get() == 1 {
                    identity_json("/dev/vda", 42_949_672_960, "QEMU", None)
                } else {
                    identity_json("/dev/vda", 64_023_257_088, "Backup Plus", Some("NA9X"))
                }
            })
        } else {
            Script::default()
        };
        let mut exec = script_with(mounted(base, 7, "/dev/vda2", "/dev/vda1")).ok(
            "gpgv",
            "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n",
        );
        if case == Block::TuneFails {
            exec = exec.fail("btrfstune", "ERROR: superblock checksum mismatch");
        } else {
            exec = exec.respond("btrfstune -M ", move |cmd| {
                let u = cmd.split_whitespace().nth(2).unwrap_or_default().to_owned();
                let hex: String = u.chars().filter(char::is_ascii_hexdigit).collect();
                let mut new = [0u8; 16];
                for (i, b) in new.iter_mut().enumerate() {
                    *b = u8::from_str_radix(hex.get(2 * i..2 * i + 2).unwrap_or("00"), 16)
                        .unwrap_or(0);
                }
                fixture::tune(&dev_w, new);
                *tuned_w.borrow_mut() = u;
                String::new()
            });
        }
        let stale = case == Block::StaleUdev;
        exec = exec.respond("lsblk -d -n -o UUID /dev/vda2", move |_| {
            if stale {
                format!("{}\n", crate::block_image::uuid_text(&IMAGE_FS))
            } else {
                format!("{}\n", tuned_r.borrow())
            }
        });
        let m = Machine {
            root: t.path().to_owned(),
            exec,
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        if case == Block::Swapped {
            assert!(
                matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[6]
                    && message.contains("now another disk")
                    && message.contains("The block image was not written")),
                "{r:?}"
            );
        } else {
            assert!(r.is_ok(), "{case:?}: {r:?}");
        }
        let seen = m.exec.seen();
        let after = std::fs::read(&dev).unwrap_or_default();
        (seen, events, after, image)
    }

    /// ADR 0088: with the block image, step 7 writes it onto the root
    /// partition as it is, gives it its own UUID before it is mounted,
    /// mounts the subvolumes it brings, grows it, puts /boot on the ESP;
    /// no file system is made, no subvolume created, no file unpacked or
    /// copied into the root.
    #[test]
    fn step_7_writes_the_block_image_tunes_mounts_and_grows_it() {
        let (seen, events, dev, image) = block_install(Block::Good);
        for never in [
            "mkfs.btrfs",
            "btrfs subvolume create",
            "pacstrap",
            "mount -t squashfs",
        ] {
            assert!(
                !seen.iter().any(|c| c.starts_with(never)),
                "{never}: {seen:?}"
            );
        }
        assert!(!seen.iter().any(|c| c.contains("root.tar.zst")), "{seen:?}");
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let at = |p: &str| seen.iter().position(|c| c.contains(p));
        let tune = pos("btrfstune -M ");
        let mount = pos("mount -t btrfs -o subvol=@,compress=zstd:1,noatime /dev/vda2 /mnt");
        let grow = pos("btrfs filesystem resize max /mnt");
        let boot = at("boot.tar.zst /mnt/boot");
        let fat = pos("mkfs.fat");
        assert!(in_order(fat, tune), "{seen:?}");
        assert!(
            in_order(tune, pos("lsblk -d -n -o UUID /dev/vda2")),
            "{seen:?}"
        );
        assert!(
            in_order(pos("lsblk -d -n -o UUID /dev/vda2"), mount),
            "{seen:?}"
        );
        assert!(in_order(mount, grow), "{seen:?}");
        assert!(in_order(grow, boot), "{seen:?}");
        // ADR 0090: the image's single metadata made DUP once it is grown.
        let dup = pos("btrfs balance start -mconvert=dup,soft /mnt");
        assert!(in_order(grow, dup), "{seen:?}");
        assert!(in_order(dup, boot), "{seen:?}");
        assert!(
            in_order(
                boot,
                at("simurvan-keyring /mnt /run/simurvan/install/keyring.log")
            ),
            "{seen:?}"
        );
        assert!(in_order(grow, pos("genfstab")), "{seen:?}");
        // The copy: the image's bytes, but for its superblock (btrfstune's),
        // and nothing past it.
        let n = image.len();
        assert_eq!(dev.len(), 4 << 20, "the partition keeps its size");
        assert_eq!(&dev[..0x1_0000], &image[..0x1_0000]);
        assert_eq!(&dev[0x1_1000..n], &image[0x1_1000..n]);
        assert!(dev[n..].iter().all(|b| *b == 0xee));
        let sb = crate::block_image::Super::parse(&dev[0x1_0000..0x1_1000]).expect("btrfs");
        assert_ne!(sb.fsid, IMAGE_FS, "its own UUID");
        assert_eq!(sb.metadata_uuid, Some(IMAGE_FS));
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(s)
                if s.starts_with("the block image is written: 0 MiB")
                    && s.contains(&crate::block_image::uuid_text(&sb.fsid))
                    && s.contains("grown to 4 MiB")
                    && s.contains("metadata made DUP"))),
            "{events:?}"
        );
        // The timeline (tests/e2e/live-lib.sh) sees the write, checked as it
        // goes, as one stretch of step 7: the image is read once (ADR 0097).
        let details: Vec<&String> = events
            .iter()
            .filter_map(|e| match e {
                Event::Detail(d) if d.starts_with("$ simurvan-installer: ") => Some(d),
                _ => None,
            })
            .collect();
        assert_eq!(details.len(), 1, "{details:?}");
        assert!(details[0].contains("write") && details[0].contains("sha256"));
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(s)
                if s.contains("step 7 writes the root file system"))),
            "{events:?}"
        );
    }

    /// ADR 0088, 0097: a block image that is not as the manifest says, or
    /// that the manifest does not cover, is never kept: the file system is
    /// made and the files copied, as without it. One the manifest does not
    /// cover is never written; one that is not as built is found so as it
    /// is written (one read, audit IC-3), and what was written is zeroed
    /// again before the fallback: no byte of it stays, nothing past it is
    /// touched, and no btrfs is left there to tune or mount.
    #[test]
    fn a_block_image_not_as_built_is_never_kept_and_files_are_copied() {
        for case in [Block::Changed, Block::Unlisted] {
            let (seen, events, dev, image) = block_install(case);
            if case == Block::Changed {
                let n = image.len();
                assert!(
                    dev[..n].iter().all(|b| *b == 0),
                    "{case:?}: nothing of the image is kept"
                );
                assert!(
                    dev[n..].iter().all(|b| *b == 0xee),
                    "{case:?}: nothing past it is written"
                );
                assert!(crate::block_image::Super::parse(&dev[0x1_0000..0x1_1000]).is_err());
            } else {
                assert!(
                    dev.iter().all(|b| *b == 0xee),
                    "{case:?}: nothing written to the partition"
                );
            }
            assert!(!seen.iter().any(|c| c.starts_with("btrfstune")), "{seen:?}");
            let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
            let at = |p: &str| seen.iter().position(|c| c.contains(p));
            let mkfs = pos("mkfs.btrfs -f -L simurvan /dev/vda2");
            assert!(mkfs.is_some(), "{case:?}: {seen:?}");
            assert!(in_order(mkfs, pos("btrfs subvolume create /mnt/@")));
            assert!(in_order(mkfs, at("root.tar.zst /mnt")), "{seen:?}");
            let want = if case == Block::Changed {
                "not as built"
            } else {
                "not in the medium's signed manifest"
            };
            assert!(
                events.iter().any(|e| matches!(e, Event::Note(s)
                    if s.starts_with("the block image is not used (") && s.contains(want)
                        && s.ends_with("the files are copied instead"))),
                "{case:?}: {events:?}"
            );
            assert!(
                !seen
                    .iter()
                    .any(|c| c.starts_with("btrfs filesystem resize"))
            );
        }
    }

    /// ADR 0088: a copy that cannot be made the machine's own (btrfstune
    /// fails, or udev keeps the image's UUID, which genfstab would write
    /// into fstab) is not used: unmounted, made anew, the files copied.
    #[test]
    fn a_block_image_that_cannot_be_made_its_own_falls_back_to_files() {
        for case in [Block::TuneFails, Block::StaleUdev] {
            let (seen, events, _, _) = block_install(case);
            let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
            let at = |p: &str| seen.iter().position(|c| c.contains(p));
            let tune = pos("btrfstune -M ");
            let mkfs = pos("mkfs.btrfs -f -L simurvan /dev/vda2");
            // The fallback's own unmount, not the one of step 2.
            let unmount = seen.iter().rposition(|c| c == "umount -R /mnt");
            assert!(in_order(tune, unmount), "{case:?}: {seen:?}");
            assert!(in_order(unmount, mkfs), "{case:?}: {seen:?}");
            assert!(
                in_order(mkfs, at("root.tar.zst /mnt")),
                "{case:?}: {seen:?}"
            );
            assert!(
                !seen
                    .iter()
                    .any(|c| c.starts_with("btrfs filesystem resize"))
            );
            let want = if case == Block::TuneFails {
                "superblock checksum mismatch"
            } else {
                "not the new"
            };
            assert!(
                events.iter().any(|e| matches!(e, Event::Note(s)
                    if s.starts_with("the block image is not used (") && s.contains(want))),
                "{case:?}: {events:?}"
            );
        }
    }

    /// Without the block image on the medium nothing of ADR 0088 runs:
    /// step 4 makes the file system as before.
    #[test]
    fn without_a_block_image_step_4_makes_the_file_system_as_before() {
        let seen = image_install(false);
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(in_order(
            pos("mkfs.btrfs -f -L simurvan /dev/vda2"),
            pos("btrfs subvolume create /mnt/@")
        ));
        assert!(!seen.iter().any(|c| c.starts_with("btrfstune")));
    }

    /// An image that is not as built stops the install before step 6.
    #[test]
    fn a_changed_image_stops_the_install() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let mnt = t.path().join("run/archiso/bootmnt");
        let put = |rel: &str, b: &[u8]| {
            let p = mnt.join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&mnt)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        put("simurvan/image/root.tar.zst", b"root");
        put("simurvan/image/boot.tar.zst", b"boot");
        put("simurvan/image/shared.list", b"");
        put("arch/x86_64/airootfs.sfs", b"sfs");
        let manifest =
            crate::medium::write_manifest(simurvan_system::Arch::X86_64, &mnt).unwrap_or_default();
        put("simurvan/medium.sha256", manifest.as_bytes());
        put("simurvan/medium.sha256.sig", b"sig");
        put("simurvan/image/root.tar.zst", b"changed");
        let key = t.path().join("usr/local/share/simurvan/medium/key.gpg");
        assert!(std::fs::create_dir_all(key.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&key, b"key").is_ok());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script().ok(
                "gpgv",
                "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[5] && message.contains("not as built")),
            "{r:?}"
        );
        assert!(!m.exec.seen().iter().any(|c| c.contains("zstd -dc")));
    }

    #[test]
    fn a_build_the_image_holds_is_known_by_its_local_database_entry() {
        let t = tempfile::tempdir().expect("temp dir");
        let db = t.path().join("var/lib/pacman/local/hyprland-0.57.2-2.1");
        assert!(std::fs::create_dir_all(&db).is_ok());
        assert!(std::fs::write(db.join("desc"), "%NAME%\nhyprland\n").is_ok());
        assert!(installed_build(
            t.path(),
            "hyprland-0.57.2-2.1-x86_64.pkg.tar.zst"
        ));
        assert!(!installed_build(
            t.path(),
            "hyprland-0.57.2-3-x86_64.pkg.tar.zst"
        ));
        assert!(!installed_build(
            t.path(),
            "quickshell-0.2-1-x86_64.pkg.tar.zst"
        ));
        assert!(!installed_build(t.path(), "hyprland"));
        assert!(!installed_build(t.path(), "../x-1-1-any.pkg.tar.zst"));
    }

    #[test]
    fn everything_is_synced_before_the_install_is_marked_installed() {
        // ADR 0039: files are not synced one by one; one sync comes before
        // the mark, so a power cut never leaves a marked install that is
        // not all on the disk.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let marker = t.path().join("mnt/var/lib/simurvan/installed");
        let seen_at_sync = std::rc::Rc::new(std::cell::RefCell::new(Vec::new()));
        let (s, mk) = (seen_at_sync.clone(), marker.clone());
        let base = script().effect("sync", move || s.borrow_mut().push(mk.exists()));
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), base, OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        assert!(marker.exists());
        let at = seen_at_sync.borrow().clone();
        assert_eq!(at.first(), Some(&false), "no sync before the mark: {at:?}");
        assert_eq!(at.last(), Some(&true), "no sync after the mark: {at:?}");
    }

    /// What pacstrap leaves in the new system's database: `names`, as the
    /// local entries `NAME-1-1/desc`.
    fn installed(t: &Path, names: &[&str]) {
        for n in names {
            let d = t.join(format!("mnt/var/lib/pacman/local/{n}-1-1"));
            assert!(std::fs::create_dir_all(&d).is_ok());
            assert!(std::fs::write(d.join("desc"), format!("%NAME%\n{n}\n")).is_ok());
        }
    }

    /// An install without the image on a recorded machine (ADR 0042 H2a).
    fn hardware_install(
        fixture: &str,
        exec: Script,
        names: &[&str],
    ) -> (
        tempfile::TempDir,
        Vec<String>,
        Vec<Event>,
        serde_json::Value,
    ) {
        let t = tempfile::tempdir().expect("temp dir");
        hardware_install_in(t, fixture, exec, names)
    }

    /// [`hardware_install`] in the root `t`.
    fn hardware_install_in(
        t: tempfile::TempDir,
        fixture: &str,
        exec: Script,
        names: &[&str],
    ) -> (
        tempfile::TempDir,
        Vec<String>,
        Vec<Event>,
        serde_json::Value,
    ) {
        setup(t.path());
        let built = crate::fake::machine(t.path(), &crate::fake::fixture(fixture));
        assert!(built.is_ok(), "{built:?}");
        installed(t.path(), names);
        let unit = t.path().join("mnt/usr/lib/systemd/system/thermald.service");
        assert!(std::fs::create_dir_all(unit.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&unit, "[Unit]\n").is_ok());
        // nvidia-580xx-utils ships NVIDIA's suspend units (ADR 0047).
        if names.contains(&"nvidia-580xx-utils") {
            for u in ["nvidia-hibernate", "nvidia-resume", "nvidia-suspend"] {
                let f = unit.with_file_name(format!("{u}.service"));
                assert!(std::fs::write(f, "[Unit]\n").is_ok());
            }
        }
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), exec, OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        // One more try of a repository read, at once.
        let env = Env {
            arch: "x86_64".into(),
            sync_retry: vec![std::time::Duration::ZERO],
            ..Env::default()
        };
        let r = install(&m, &env, &c, &mut |e| events.push(e));
        assert!(r.is_ok(), "{r:?}");
        let rec = std::fs::read_to_string(t.path().join("mnt/var/lib/simurvan/hardware-plan.json"))
            .unwrap_or_default();
        let v = serde_json::from_str(&rec).unwrap_or_default();
        let seen = m.exec.seen();
        (t, seen, events, v)
    }

    /// An install from the image (ADR 0027) on a recorded Intel laptop
    /// with a Turing GPU, the medium carrying a driver cache (ADR 0045)
    /// without NVIDIA's packages (`tamper`: one file of it not as built).
    /// `exec` gets the test's root and answers the rest; the image holds
    /// `held`.
    fn cache_install(
        exec: impl FnOnce(&Path) -> Script,
        held: &[&str],
        tamper: bool,
    ) -> Option<(
        tempfile::TempDir,
        Vec<String>,
        Vec<Event>,
        serde_json::Value,
    )> {
        let t = tempfile::tempdir().ok()?;
        setup(t.path());
        let built = crate::fake::machine(
            t.path(),
            &crate::fake::fixture("laptop-intel-nvidia-turing.txt"),
        );
        assert!(built.is_ok(), "{built:?}");
        installed(t.path(), held);
        let unit = t.path().join("mnt/usr/lib/systemd/system/thermald.service");
        assert!(std::fs::create_dir_all(unit.parent()?).is_ok());
        assert!(std::fs::write(&unit, "[Unit]\n").is_ok());
        let md = t.path().join("run/archiso/bootmnt");
        let put = |rel: &str, b: &[u8]| {
            let p = md.join(rel);
            assert!(std::fs::create_dir_all(p.parent().unwrap_or(&md)).is_ok());
            assert!(std::fs::write(p, b).is_ok());
        };
        put("simurvan/image/root.tar.zst", b"root");
        put("simurvan/image/boot.tar.zst", b"boot");
        put("simurvan/image/shared.list", b"");
        put("arch/x86_64/airootfs.sfs", b"sfs");
        let mut ix = crate::driver_cache::Index {
            snapshot: "2026/11/29".into(),
            ..Default::default()
        };
        for (top, deps) in [
            ("intel-media-driver", &["intel-gmmlib"][..]),
            ("thermald", &[][..]),
            ("vulkan-intel", &[][..]),
        ] {
            let mut list = vec![top.to_owned()];
            list.extend(deps.iter().map(|d| (*d).to_owned()));
            for n in &list {
                let f = format!("{n}-1-1-x86_64.pkg.tar.zst");
                put(&format!("simurvan/drivers/{f}"), f.as_bytes());
                put(&format!("simurvan/drivers/{f}.sig"), b"sig");
                ix.files.insert(n.clone(), f);
            }
            list.sort();
            ix.needs.insert(top.to_owned(), list);
        }
        put("simurvan/drivers/index.txt", ix.render().as_bytes());
        let manifest =
            crate::medium::write_manifest(simurvan_system::Arch::X86_64, &md).unwrap_or_default();
        put("simurvan/medium.sha256", manifest.as_bytes());
        put("simurvan/medium.sha256.sig", b"sig");
        if tamper {
            put(
                "simurvan/drivers/thermald-1-1-x86_64.pkg.tar.zst",
                b"changed",
            );
        }
        let key = t.path().join("usr/local/share/simurvan/medium/key.gpg");
        assert!(std::fs::create_dir_all(key.parent()?).is_ok());
        assert!(std::fs::write(&key, b"key").is_ok());
        let c = confirmed()?;
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), exec(t.path()), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let env = Env {
            arch: "x86_64".into(),
            ..Env::default()
        };
        let r = install(&m, &env, &c, &mut |e| events.push(e));
        assert!(r.is_ok(), "{r:?}");
        let rec = std::fs::read_to_string(t.path().join("mnt/var/lib/simurvan/hardware-plan.json"))
            .unwrap_or_default();
        let v = serde_json::from_str(&rec).unwrap_or_default();
        let seen = m.exec.seen();
        Some((t, seen, events, v))
    }

    const VALIDSIG: &str =
        "[GNUPG:] GOODSIG X\n[GNUPG:] VALIDSIG 0123456789ABCDEF0123456789ABCDEF01234567 x\n";
    const FROM_CACHE: &str =
        "arch-chroot /mnt pacman --config /var/tmp/simurvan-drivers.conf -U --noconfirm --needed ";
    const CACHED: [&str; 4] = [
        "intel-gmmlib",
        "intel-media-driver",
        "thermald",
        "vulkan-intel",
    ];

    #[test]
    fn an_offline_install_takes_the_drivers_from_the_cache_and_leaves_nvidia_for_the_first_boot() {
        let (t, seen, events, v) = cache_install(
            |root| {
                let root = root.to_owned();
                script()
                    .ok("gpgv", VALIDSIG)
                    .ok("gpgv", VALIDSIG)
                    .effect(FROM_CACHE, move || installed(&root, &CACHED))
            },
            &["intel-ucode", "amd-ucode"],
            false,
        )
        .expect("test fixture");
        let u = seen.iter().find(|c| c.starts_with(FROM_CACHE));
        assert_eq!(
            u.map(|c| c.trim_start_matches(FROM_CACHE)),
            Some(
                "/var/cache/pacman/pkg/intel-gmmlib-1-1-x86_64.pkg.tar.zst /var/cache/pacman/pkg/intel-media-driver-1-1-x86_64.pkg.tar.zst /var/cache/pacman/pkg/thermald-1-1-x86_64.pkg.tar.zst /var/cache/pacman/pkg/vulkan-intel-1-1-x86_64.pkg.tar.zst"
            ),
            "{seen:?}"
        );
        // Each file with its signature in the new system's own cache.
        for n in CACHED {
            let f = t.path().join(format!(
                "mnt/var/cache/pacman/pkg/{n}-1-1-x86_64.pkg.tar.zst"
            ));
            assert!(f.is_file() && f.with_extension("zst.sig").is_file(), "{n}");
        }
        // The configuration does not stay behind.
        assert!(!t.path().join("mnt/var/tmp/simurvan-drivers.conf").exists());
        // Nothing is downloaded; NVIDIA's row waits for the first boot.
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("pacstrap") || c.contains("pacman-fetch")),
            "{seen:?}"
        );
        assert_eq!(v["source"], "image");
        assert_eq!(v["rows"][3]["row"], "nvidia-turing-and-newer");
        assert_eq!(v["rows"][3]["status"], "pending");
        assert_eq!(v["rows"][3]["later"], true);
        assert_eq!(v["rows"][2]["status"], "applied", "{v}");
        // prime-run waits with the driver of its GPU, for the same boot.
        assert_eq!(v["rows"][4]["row"], "nvidia-hybrid");
        assert_eq!(v["rows"][4]["status"], "pending");
        assert_eq!(v["rows"][4]["later"], true);
        assert_eq!(
            v["later"],
            serde_json::json!([
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils"
            ])
        );
        assert_eq!(
            v["added"],
            serde_json::json!(["intel-media-driver", "thermald", "vulkan-intel"]),
            "{v}"
        );
        assert_eq!(v["cached"], serde_json::json!(CACHED));
        assert_eq!(v["enabled"], serde_json::json!(["thermald.service"]));
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| !l.contains("nvidia"))
        );
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt systemctl enable simurvan-hardware-later.timer"),
            "{seen:?}"
        );
        assert!(
            notes(&events).iter().any(|n| n.starts_with(
                "4 packages (0 MiB) from the medium's driver cache, checked: intel-gmmlib, intel-media-driver"
            )),
            "{events:?}"
        );
    }

    #[test]
    fn a_row_demoted_after_an_image_install_never_counts_the_images_packages_as_added() {
        // Audit IL-04: the image holds the microcode; vulkan-intel, from
        // the cache, is not in the new system's database afterwards, so
        // its row waits. What the record says the install added is still
        // only what came on top of the image (thermald, from the cache).
        let (_t, _seen, _events, v) = cache_install(
            |root| {
                let root = root.to_owned();
                script()
                    .ok("gpgv", VALIDSIG)
                    .ok("gpgv", VALIDSIG)
                    .effect(FROM_CACHE, move || {
                        installed(&root, &["intel-gmmlib", "intel-media-driver", "thermald"]);
                    })
            },
            &["intel-ucode", "amd-ucode"],
            false,
        )
        .expect("test fixture");
        assert_eq!(v["source"], "image");
        let pending: Vec<&str> = v["rows"]
            .as_array()
            .into_iter()
            .flatten()
            .filter(|r| {
                r["status"] == "pending"
                    && r["why"]
                        .as_str()
                        .is_some_and(|w| w.contains("vulkan-intel"))
            })
            .filter_map(|r| r["row"].as_str())
            .collect();
        assert_eq!(pending.len(), 1, "{v}");
        let added: Vec<&str> = v["added"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(serde_json::Value::as_str)
            .collect();
        assert_eq!(added, ["thermald"], "{v}");
        for own in ["intel-ucode", "amd-ucode"] {
            assert!(!added.contains(&own), "{own} came with the image: {v}");
        }
        // Nor is a package the database does not list said to have come
        // from the cache.
        assert!(
            !v["cached"]
                .as_array()
                .into_iter()
                .flatten()
                .any(|p| p == "vulkan-intel"),
            "{v}"
        );
    }

    #[test]
    fn a_failed_cache_install_leaves_the_base_system_whole_and_the_rows_for_the_first_boot() {
        // pacman refuses (a signature, a file): the image is installed as
        // it is, every row with packages waits for the network.
        let (_t, seen, events, v) = cache_install(
            |_| {
                script()
                    .ok("gpgv", VALIDSIG)
                    .ok("gpgv", VALIDSIG)
                    .fail(FROM_CACHE, "error: thermald: signature is unknown trust")
            },
            &["intel-ucode", "amd-ucode"],
            false,
        )
        .expect("test fixture");
        assert!(seen.iter().any(|c| c.starts_with(FROM_CACHE)));
        assert!(
            v["rows"].as_array().is_some_and(|r| r
                .iter()
                .skip(1)
                .all(|o| o["status"] == "pending" && o["later"] == true)),
            "{v}"
        );
        assert_eq!(
            v["rows"][0]["status"], "applied",
            "intel-ucode is in the image: {v}"
        );
        assert!(v["cached"].as_array().is_some_and(Vec::is_empty));
        assert!(
            v["fallback"][0]
                .as_str()
                .is_some_and(|f| f.starts_with("installing from the driver cache failed")),
            "{v}"
        );
        assert!(
            v["enabled"].as_array().is_some_and(Vec::is_empty),
            "no thermald.service without thermald"
        );
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt systemctl enable simurvan-hardware-later.timer")
        );
        assert!(
            notes(&events)
                .iter()
                .any(|n| n.contains("thermald: signature is unknown trust")),
            "{events:?}"
        );
    }

    #[test]
    fn a_cache_file_not_as_built_is_never_installed() {
        let (t, seen, _events, v) = cache_install(
            |_| script().ok("gpgv", VALIDSIG).ok("gpgv", VALIDSIG),
            &["intel-ucode", "amd-ucode"],
            true,
        )
        .expect("test fixture");
        assert!(!seen.iter().any(|c| c.starts_with(FROM_CACHE)), "{seen:?}");
        assert!(
            !t.path()
                .join("mnt/var/cache/pacman/pkg/thermald-1-1-x86_64.pkg.tar.zst")
                .exists()
        );
        assert!(
            v["fallback"][0]
                .as_str()
                .is_some_and(|f| f.contains("not as built")),
            "{v}"
        );
        assert_eq!(v["rows"][1]["later"], true);
    }

    #[test]
    fn a_medium_whose_signature_fails_installs_nothing_from_its_cache() {
        // The image's own check passes; the cache's check of the same
        // manifest does not (gpgv answers nothing): the rows wait.
        let (_t, seen, _events, v) = cache_install(
            |_| script().ok("gpgv", VALIDSIG),
            &["intel-ucode", "amd-ucode"],
            false,
        )
        .expect("test fixture");
        assert!(!seen.iter().any(|c| c.starts_with(FROM_CACHE)), "{seen:?}");
        assert!(
            v["rows"][3]["why"]
                .as_str()
                .is_some_and(|w| w.contains("not in this medium's driver cache (not used: ")),
            "{v}"
        );
        assert_eq!(v["later"].as_array().map(Vec::len), Some(7), "{v}");
    }

    const TURING: [&str; 8] = [
        "intel-media-driver",
        "intel-ucode",
        "libva-nvidia-driver",
        "nvidia-open",
        "nvidia-prime",
        "nvidia-utils",
        "thermald",
        "vulkan-intel",
    ];

    fn notes(events: &[Event]) -> Vec<&str> {
        events
            .iter()
            .filter_map(|e| match e {
                Event::Note(n) => n.strip_prefix("hardware: "),
                _ => None,
            })
            .collect()
    }

    #[test]
    fn firmware_is_installed_silent_on_the_network() {
        // ADR 0221: fwupd's settings and the LVFS remote (off) copied into
        // place, fwupd's refresh timer and passim masked, nothing enabled
        // that would ask the network before the person says yes.
        let (_t, seen, _events, _v) =
            hardware_install("laptop-intel-nvidia-turing.txt", script(), &TURING);
        for want in [
            "arch-chroot /mnt install -m 0640 /usr/share/simurvan/fwupd/fwupd.conf /etc/fwupd/fwupd.conf",
            "arch-chroot /mnt install -m 0644 /usr/share/simurvan/fwupd/lvfs.conf /etc/fwupd/remotes.d/lvfs.conf",
            "arch-chroot /mnt systemctl mask fwupd-refresh.timer passim.service",
        ] {
            assert!(seen.iter().any(|c| c == want), "{want}: {seen:?}");
        }
        assert!(
            !seen.iter().any(|c| c.contains("systemctl enable")
                && (c.contains("fwupd-refresh") || c.contains("passim"))),
            "{seen:?}"
        );
    }

    /// ADR 0222: the install enables what baseline.conf lists, with its
    /// own first-boot units, and leaves the record of what the new machine
    /// has, so a later deliberate removal is the person's.
    #[test]
    fn the_install_applies_the_baseline_and_records_it() {
        let (t, seen, _events, _v) =
            hardware_install("laptop-intel-nvidia-turing.txt", script(), &TURING);
        let enable = seen
            .iter()
            .find(|c| c.starts_with("arch-chroot /mnt systemctl enable snapper-timeline.timer"))
            .cloned()
            .unwrap_or_default();
        let baseline = simurvan_system::baseline::compiled();
        for u in simurvan_system::baseline::enabled(&baseline)
            .into_iter()
            .chain([
                "simurvan-firstboot.service",
                "simurvan-apps-online.service",
                "fstrim.timer",
            ])
        {
            assert!(enable.split_whitespace().any(|w| w == u), "{u}: {enable}");
        }
        let record = std::fs::read_to_string(
            t.path()
                .join("mnt")
                .join(simurvan_system::baseline::RECORD.trim_start_matches('/')),
        )
        .unwrap_or_default();
        assert!(
            simurvan_system::baseline::Record::from_json(&record).is_some(),
            "{record}"
        );
    }

    #[test]
    fn the_hardware_plan_joins_the_one_pacstrap_and_is_applied_and_kept() {
        let (t, seen, events, v) =
            hardware_install("laptop-intel-nvidia-turing.txt", script(), &TURING);
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        // Checked with the base set before anything is downloaded.
        let check = seen.iter().position(|c| {
            c.starts_with("pacman -Sp --root /")
                && c.contains("/run/simurvan/install/fetch-root --print-format %n -- base linux ")
        });
        assert!(check.is_some(), "{seen:?}");
        assert!(check < pos("bash /usr/local/share/simurvan/packaging/pacman-fetch.sh"));
        // One download and one pacstrap, each with the hardware packages once.
        let fetches: Vec<&String> = seen
            .iter()
            .filter(|c| c.starts_with("bash /usr/local/share/simurvan/packaging/pacman-fetch.sh"))
            .collect();
        let straps: Vec<&String> = seen.iter().filter(|c| c.starts_with("pacstrap")).collect();
        assert_eq!((fetches.len(), straps.len()), (1, 1), "{seen:?}");
        for line in [fetches[0], straps[0]] {
            let words: Vec<&str> = line.split_whitespace().collect();
            for p in TURING {
                assert_eq!(words.iter().filter(|w| **w == p).count(), 1, "{p}: {line}");
            }
            assert!(line.ends_with(
                " intel-media-driver libva-nvidia-driver nvidia-open nvidia-prime nvidia-utils thermald vulkan-intel"
            ), "{line}");
        }
        // The service, enabled with the others' step, before the initramfs.
        let enable = pos("arch-chroot /mnt systemctl enable thermald.service");
        assert!(enable.is_some(), "{seen:?}");
        // The NVIDIA arguments in every boot entry, after the installer's.
        let tm = Machine {
            root: t.path().join("mnt"),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        let cfg = simurvan_system::limine::read_config(&tm);
        assert!(
            cfg.as_ref()
                .is_ok_and(
                    |c| c.entries.iter().filter(|e| !e.cmdline.is_empty()).all(|e| e
                        .cmdline
                        .contains(" vt.default_blu=36 plymouth.enable=0 nvidia_drm.fbdev=1 nvidia_drm.modeset=1"))
                ),
            "{cfg:?}"
        );
        // No module lines in the table yet: no file.
        assert!(
            !t.path()
                .join("mnt/etc/modprobe.d/simurvan-hardware.conf")
                .exists()
        );
        // The record says all of it.
        assert_eq!(v["source"], "pacstrap");
        assert_eq!(
            v["added"],
            serde_json::json!([
                "intel-media-driver",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "thermald",
                "vulkan-intel"
            ])
        );
        assert_eq!(v["enabled"], serde_json::json!(["thermald.service"]));
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| l.starts_with("root=UUID=") && l.ends_with("nvidia_drm.modeset=1"))
        );
        assert_eq!(v["fallback"], serde_json::json!([]));
        assert_eq!(v["plan"]["primary_gpu"], "0000:00:02.0");
        // And the journal: the plan at the start, what was done at the end.
        assert!(events.iter().any(|e| matches!(e, Event::Note(n) if n
            == "hardware plan (ADR 0042): intel-microcode, intel-thermald, intel-gpu-gen8-to-gen11, nvidia-turing-and-newer, nvidia-hybrid")), "{events:?}");
        let n = notes(&events);
        assert_eq!(n.len(), 5, "{n:?}");
        assert!(n[3].starts_with(
            "nvidia-turing-and-newer: libva-nvidia-driver, nvidia-open, nvidia-utils; kernel"
        ));
    }

    #[test]
    fn a_failed_hardware_transaction_installs_the_base_set_alone() {
        let exec = script().fail(
            "pacstrap",
            "error: failed to commit transaction (conflicting files)",
        );
        let (_t, seen, events, v) =
            hardware_install("laptop-intel-nvidia-turing.txt", exec, &["intel-ucode"]);
        let straps: Vec<&String> = seen.iter().filter(|c| c.starts_with("pacstrap")).collect();
        assert_eq!(straps.len(), 2, "{seen:?}");
        assert!(straps[0].contains("nvidia-open"));
        assert!(
            !straps[1].contains("nvidia") && !straps[1].contains("thermald"),
            "{}",
            straps[1]
        );
        assert!(
            !seen.iter().any(|c| c.contains("enable thermald.service")),
            "{seen:?}"
        );
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| !l.contains("nvidia"))
        );
        assert_eq!(v["packages"], serde_json::json!([]));
        assert!(
            v["rows"]
                .as_array()
                .is_some_and(|r| r.iter().all(|o| o["status"] == "pending"))
        );
        let why = "pacstrap with the hardware packages failed (pacstrap failed (exit 1): error: failed to commit transaction (conflicting files)); the base set alone is installed";
        assert_eq!(v["fallback"], serde_json::json!([why]), "{v}");
        assert!(notes(&events).contains(&why), "{events:?}");
        assert!(
            notes(&events)
                .last()
                .is_some_and(|l| l.starts_with("fell back to the base set: "))
        );
    }

    #[test]
    fn a_row_pacman_refuses_waits_and_the_rest_is_installed() {
        // Together refused; then row by row: only the NVIDIA driver's row.
        // prime-run waits with it: nvidia-prime alone would bring NVIDIA's
        // user space with no NVIDIA module.
        let exec = script()
            .fail("pacman -Sp", "error: target not found: nvidia-open")
            .ok("pacman -Sp", "")
            .ok("pacman -Sp", "")
            .fail("pacman -Sp", "error: target not found: nvidia-open")
            .ok("pacman -Sp", "");
        let names = [
            "intel-media-driver",
            "intel-ucode",
            "nvidia-prime",
            "thermald",
            "vulkan-intel",
        ];
        let (_t, seen, _events, v) =
            hardware_install("laptop-intel-nvidia-turing.txt", exec, &names);
        assert_eq!(
            seen.iter().filter(|c| c.starts_with("pacman -Sp")).count(),
            5,
            "{seen:?}"
        );
        let strap = seen
            .iter()
            .find(|c| c.starts_with("pacstrap"))
            .cloned()
            .unwrap_or_default();
        assert!(
            !strap.contains("nvidia-open") && !strap.contains("nvidia-utils"),
            "{strap}"
        );
        assert!(
            strap.ends_with(" intel-media-driver thermald vulkan-intel"),
            "{strap}"
        );
        assert_eq!(v["rows"][3]["status"], "pending");
        assert!(
            v["rows"][3]["why"]
                .as_str()
                .is_some_and(|w| w.starts_with("refused by pacman: ")),
            "{v}"
        );
        assert_eq!(v["rows"][4]["row"], "nvidia-hybrid");
        assert_eq!(v["rows"][4]["status"], "pending");
        assert_eq!(
            v["rows"][4]["why"],
            "it waits for nvidia-turing-and-newer, the driver of the same GPU"
        );
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| !l.contains("nvidia_drm"))
        );
        assert_eq!(v["enabled"], serde_json::json!(["thermald.service"]));
    }

    const REPO_SH: &str = "bash /usr/local/share/simurvan/packaging/pacman-repo.sh";
    const NONFREE_SECTION: &str = "[simurvan-nonfree]\nSigLevel = Required DatabaseRequired\nServer = https://github.com/simurlabs/pkgs/releases/download/testing-nonfree\n";

    /// The live system's pacman.conf, and what `pacman-repo.sh` writes into
    /// the new system's when it finds a nonfree package installed.
    fn with_nonfree(exec: Script, t: &Path, writes_section: bool) -> Script {
        assert!(std::fs::create_dir_all(t.join("etc")).is_ok());
        assert!(
            std::fs::write(
                t.join("etc/pacman.conf"),
                "[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n"
            )
            .is_ok()
        );
        let conf = t.join("mnt/etc/pacman.conf");
        exec.effect(&format!("{REPO_SH} /mnt/etc/pacman.conf"), move || {
            let mut c =
                String::from("[options]\n# BEGIN simurvan repository\n[simurvan]\nServer = x\n");
            if writes_section {
                c.push('\n');
                c.push_str(NONFREE_SECTION);
            }
            c.push_str("# END simurvan repository\n\n[core]\n");
            assert!(std::fs::create_dir_all(conf.parent().unwrap_or(Path::new("/"))).is_ok());
            assert!(std::fs::write(&conf, c).is_ok());
        })
    }

    /// An install of the Pascal desktop with `exec`, `names` installed by
    /// pacstrap, and the live pacman.conf in place (ADR 0043).
    fn pascal_install(
        exec: impl FnOnce(&Path) -> Script,
        names: &[&str],
    ) -> (
        tempfile::TempDir,
        Vec<String>,
        Vec<Event>,
        serde_json::Value,
    ) {
        // hardware_install makes its own root; the live pacman.conf and the
        // effects need it before the run, so the script is made from it.
        let holder = tempfile::tempdir().expect("temp dir");
        let script = exec(holder.path());
        let (t, seen, events, v) =
            hardware_install_in(holder, "desktop-nvidia-pascal.txt", script, names);
        (t, seen, events, v)
    }

    #[test]
    fn a_pascal_desktop_gets_its_driver_from_simurvan_nonfree_in_the_one_pacstrap() {
        let (t, seen, events, v) = pascal_install(
            |t| {
                with_nonfree(script(), t, true)
                    .ok(&format!("{REPO_SH} --print-nonfree"), NONFREE_SECTION)
                    .ok("pacman --config", "")
                    .ok(
                        "pacman --config",
                        "base 1-1\nlinux 7.3.6.arch1-1\nnvidia-580xx-utils 580.196.07-1\nnvidia-580xx 580.196.07-2\n",
                    )
            },
            &[
                "amd-ucode",
                "libva-nvidia-driver",
                "nvidia-580xx",
                "nvidia-580xx-utils",
            ],
        );
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let conf = t.path().join("run/simurvan/install").join(NONFREE_CONF);
        let c = conf.to_string_lossy();
        // The key first, then the repository's database, then the check
        // with the base set, all before anything is downloaded.
        let trust = pos("pacman -U --noconfirm --needed ");
        let sync = pos(&format!("pacman --config {c} --root "));
        let check = seen.iter().position(|l| {
            l.starts_with(&format!("pacman --config {c} -Sp --root "))
                && l.contains(" --print-format %n %v -- base linux ")
                && l.ends_with(" nvidia-580xx nvidia-580xx-utils")
        });
        let fetch = pos(&format!(
            "bash /usr/local/share/simurvan/packaging/pacman-fetch.sh --config {c} --root "
        ));
        assert!(
            trust.is_some() && trust < sync && sync < check && check < fetch,
            "{seen:?}"
        );
        assert!(
            seen[trust.unwrap_or_default()]
                .contains("/pkgs/simurvan-keyring-20261128-1-any.pkg.tar.zst")
        );
        assert!(seen[sync.unwrap_or_default()].ends_with(" -Sy"));
        // The configuration: the live one, and the section.
        let text = std::fs::read_to_string(&conf).unwrap_or_default();
        assert!(text.starts_with("[options]\n"), "{text}");
        assert!(text.ends_with(NONFREE_SECTION), "{text}");
        // One pacstrap, reading it, with the driver.
        let straps: Vec<&String> = seen.iter().filter(|l| l.starts_with("pacstrap")).collect();
        assert_eq!(straps.len(), 1, "{seen:?}");
        assert!(straps[0].starts_with(&format!("pacstrap -C {c} -K /mnt base linux ")));
        assert!(straps[0].ends_with(" nvidia-580xx nvidia-580xx-utils"));
        // Applied and kept: the record says from where, for which linux, and
        // that updates arrive.
        assert_eq!(v["format"], crate::hardware_install::FORMAT);
        assert_eq!(v["rows"][1]["status"], "applied");
        assert_eq!(v["nonfree"][0], "nvidia-580xx");
        // NVIDIA's suspend services, enabled with the row (ADR 0047).
        assert_eq!(
            v["enabled"],
            serde_json::json!([
                "nvidia-hibernate.service",
                "nvidia-resume.service",
                "nvidia-suspend.service"
            ]),
            "{v}"
        );
        assert!(
            seen.iter().any(|c| c
                == "arch-chroot /mnt systemctl enable nvidia-hibernate.service nvidia-resume.service nvidia-suspend.service"),
            "{seen:?}"
        );
        assert_eq!(
            v["nonfree_repo"]["server"],
            "https://github.com/simurlabs/pkgs/releases/download/testing-nonfree"
        );
        assert_eq!(v["nonfree_repo"]["linux"], "7.3.6.arch1-1");
        assert_eq!(v["nonfree_repo"]["in_pacman_conf"], true);
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| l.ends_with("nvidia_drm.fbdev=1 nvidia_drm.modeset=1"))
        );
        assert_eq!(v["fallback"].as_array().map(Vec::len), Some(0), "{v}");
        assert!(notes(&events).iter().any(|n| n.starts_with(
            "[simurvan-nonfree] is in the new system's pacman.conf (https://github.com/simurlabs/pkgs/releases/download/testing-nonfree): nvidia-580xx, nvidia-580xx-utils"
        )), "{events:?}");
    }

    /// Audit SH-8 (the installer's half): a `pacman -Sy` of
    /// `[simurvan-nonfree]` that falls between a publish's database and its
    /// signature fails once; the row used to wait for the first boot with
    /// a network for it. It is read on the next try and applied now.
    #[test]
    fn a_pascal_desktop_reads_simurvan_nonfree_on_a_second_try() {
        let (_t, seen, _events, v) = pascal_install(
            |t| {
                with_nonfree(script(), t, true)
                    .ok(&format!("{REPO_SH} --print-nonfree"), NONFREE_SECTION)
                    .fail(
                        "pacman --config",
                        "error: simurvan-nonfree: signature from \"Simurvan\" is invalid\nerror: failed to synchronize all databases (invalid or corrupted database (PGP signature))",
                    )
                    .ok("pacman --config", "")
                    .ok(
                        "pacman --config",
                        "base 1-1\nlinux 7.3.6.arch1-1\nnvidia-580xx-utils 580.196.07-1\nnvidia-580xx 580.196.07-2\n",
                    )
            },
            &[
                "amd-ucode",
                "libva-nvidia-driver",
                "nvidia-580xx",
                "nvidia-580xx-utils",
            ],
        );
        let syncs = seen
            .iter()
            .filter(|c| c.starts_with("pacman --config") && c.ends_with(" -Sy"))
            .count();
        assert_eq!(syncs, 2, "{seen:?}");
        assert_eq!(v["rows"][1]["status"], "applied", "{v}");
        assert_eq!(v["nonfree"][0], "nvidia-580xx", "{v}");
    }

    /// A Pascal install whose `[simurvan-nonfree]` part answers as `then`
    /// scripts it: the driver waits, the rest is installed as without it.
    fn pascal_pending(
        then: impl FnOnce(Script) -> Script,
    ) -> (Vec<String>, Vec<Event>, serde_json::Value) {
        let (_t, seen, events, v) =
            pascal_install(|t| then(with_nonfree(script(), t, false)), &["amd-ucode"]);
        // Never in the transaction, nor the download; pacstrap reads only
        // the snapshot; nothing compiled.
        assert!(
            !seen.iter().any(
                |c| (c.starts_with("pacstrap") || c.contains("pacman-fetch.sh"))
                    && (c.contains("580xx") || c.contains(" -C "))
                    || c.contains("linux-headers")
                    || c.contains("makepkg")
            ),
            "{seen:?}"
        );
        assert_eq!(v["rows"][1]["row"], "nvidia-maxwell-pascal-volta");
        assert_eq!(v["rows"][1]["status"], "pending");
        assert!(v["nonfree_repo"].is_null(), "{v}");
        assert_eq!(v["nonfree"].as_array().map(Vec::len), Some(0));
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| !l.contains("nvidia"))
        );
        (seen, events, v)
    }

    #[test]
    fn a_pascal_desktop_without_a_build_for_this_linux_waits_and_says_so() {
        let (seen, events, v) = pascal_pending(|s| {
            s.ok(&format!("{REPO_SH} --print-nonfree"), NONFREE_SECTION)
                .ok("pacman --config", "")
                .fail(
                    "pacman --config",
                    "error: failed to prepare transaction (could not satisfy dependencies)\n:: unable to satisfy dependency 'linux=7.3.7.arch1-1' required by nvidia-580xx",
                )
        });
        let why = "no build for this install's linux in [simurvan-nonfree] yet (pacman: unable to satisfy dependency 'linux=7.3.7.arch1-1' required by nvidia-580xx); the GPU stays on the kernel's nouveau driver";
        assert_eq!(v["rows"][1]["why"], why);
        assert!(notes(&events).iter().any(|n| *n
            == format!("nvidia-maxwell-pascal-volta: pending until the first boot with a network, {why} (libva-nvidia-driver; nvidia-580xx, nvidia-580xx-utils from [simurvan-nonfree]; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1; service nvidia-hibernate.service nvidia-resume.service nvidia-suspend.service installs then, on its own)")), "{events:?}");
        // ADR 0045: the first boot with a network tries again, the row
        // whole: its Arch package waits with the driver it serves.
        assert_eq!(v["rows"][1]["later"], true);
        assert_eq!(
            v["later"],
            serde_json::json!(["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]),
            "{v}"
        );
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt systemctl enable simurvan-hardware-later.timer"),
            "{seen:?}"
        );
    }

    #[test]
    fn a_pascal_desktop_waits_when_simurvan_nonfree_cannot_be_read() {
        let (seen, _events, v) = pascal_pending(|s| {
            let no_host = "error: failed retrieving file 'simurvan-nonfree.db' from github.com : Could not resolve host";
            s.ok(&format!("{REPO_SH} --print-nonfree"), NONFREE_SECTION)
                .fail("pacman --config", no_host)
                .fail("pacman --config", no_host)
        });
        assert!(v["rows"][1]["why"].as_str().is_some_and(|w| w.starts_with(
            "[simurvan-nonfree] could not be read (https://github.com/simurlabs/pkgs/releases/download/testing-nonfree): "
        ) && w.contains("(tried 2 times)")), "{v}");
        assert!(
            !seen
                .iter()
                .any(|c| c.contains("-Sp") && c.contains("--config"))
        );
    }

    #[test]
    fn a_pascal_desktop_waits_on_a_channel_without_simurvan_nonfree() {
        let (seen, _events, v) = pascal_pending(|s| {
            s.fail(
                &format!("{REPO_SH} --print-nonfree"),
                "pacman-repo: [simurvan-nonfree] is not published for the stable channel (NONFREE_CHANNELS: testing)",
            )
        });
        assert_eq!(
            v["rows"][1]["why"],
            "[simurvan-nonfree] is not offered to this install: bash failed (exit 1): pacman-repo: [simurvan-nonfree] is not published for the stable channel (NONFREE_CHANNELS: testing); the GPU stays on the kernel's nouveau driver"
        );
        // Nothing trusted, nothing synced.
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("pacman -U") || c.starts_with("pacman --config")),
            "{seen:?}"
        );
    }

    #[test]
    fn a_failed_pacstrap_with_simurvan_nonfree_installs_the_base_set_from_the_snapshot_alone() {
        let (_t, seen, _events, v) = pascal_install(
            |t| {
                with_nonfree(script(), t, false)
                    .ok(&format!("{REPO_SH} --print-nonfree"), NONFREE_SECTION)
                    .ok("pacman --config", "")
                    .ok("pacman --config", "linux 7.3.6.arch1-1\n")
                    .fail(
                        "pacstrap -C",
                        "error: nvidia-580xx: signature is unknown trust",
                    )
            },
            &["amd-ucode"],
        );
        let straps: Vec<&String> = seen.iter().filter(|c| c.starts_with("pacstrap")).collect();
        assert_eq!(straps.len(), 2, "{seen:?}");
        assert!(straps[0].starts_with("pacstrap -C "));
        assert!(straps[1].starts_with("pacstrap -K /mnt base ") && !straps[1].contains("580xx"));
        assert_eq!(v["rows"][1]["status"], "pending");
        assert!(
            v["kernel_cmdline"]
                .as_str()
                .is_some_and(|l| !l.contains("nvidia"))
        );
    }

    #[test]
    fn a_package_pacman_did_not_install_takes_its_service_with_it() {
        // pacstrap "succeeded", but thermald is not in the new database.
        let names = [
            "intel-media-driver",
            "intel-ucode",
            "libva-nvidia-driver",
            "nvidia-open",
            "nvidia-prime",
            "nvidia-utils",
            "vulkan-intel",
        ];
        let (_t, seen, _events, v) =
            hardware_install("laptop-intel-nvidia-turing.txt", script(), &names);
        assert!(
            !seen.iter().any(|c| c.contains("enable thermald.service")),
            "{seen:?}"
        );
        assert_eq!(v["rows"][1]["status"], "pending");
        assert_eq!(
            v["rows"][1]["why"],
            "thermald not installed on the new system"
        );
        assert_eq!(v["rows"][3]["status"], "applied");
    }

    #[test]
    fn a_whole_disk_install_takes_its_finished_names_last() {
        // ADR 0054: made with the unfinished names, renamed last of all,
        // after the factory snapshot.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let factory = seen
            .iter()
            .position(|c| c.contains("snapper --no-dbus -c root create --description"));
        assert!(factory.is_some(), "{seen:?}");
        assert!(
            pos("sgdisk -n 1:1MiB:+1GiB -t 1:ef00 -c 1:Simurvan EFI (unfinished) -n 2:0:0 -t 2:8304 -c 2:Simurvan (unfinished) /dev/vda").is_some(),
            "{seen:?}"
        );
        let renamed = pos("sgdisk -c 1:Simurvan EFI -c 2:Simurvan /dev/vda");
        assert!(renamed > factory, "{seen:?}");
        assert_eq!(
            seen.iter()
                .skip(renamed.unwrap_or(0) + 1)
                .map(String::as_str)
                .collect::<Vec<_>>(),
            [
                "udevadm trigger --action=change /dev/vda1 /dev/vda2",
                "udevadm settle"
            ],
            "{seen:?}"
        );
    }

    #[test]
    fn step_9_installs_and_checks_simurvans_neovim_beside_simurvan() {
        // ADR 0235: simurvan-nvim comes from the medium with the other own
        // packages, is checked file by file like them, and the prefix
        // `simurvan-` still takes simurvan itself, never simurvan-nvim.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let add = seen
            .iter()
            .find(|l| l.starts_with("arch-chroot /mnt pacman -U --noconfirm --needed "))
            .cloned()
            .unwrap_or_default();
        let files: Vec<&str> = add
            .split(' ')
            .filter(|w| w.starts_with("/var/tmp/"))
            .collect();
        assert!(
            files.contains(&"/var/tmp/simurvan-nvim-2026.12.18-1-x86_64.pkg.tar.zst"),
            "{seen:?}"
        );
        assert!(
            files.contains(&"/var/tmp/simurvan-0.0.1.r1.gabc-1-x86_64.pkg.tar.zst"),
            "{seen:?}"
        );
        assert_eq!(files.len(), 11, "{add}");
        let checked = seen
            .iter()
            .position(|l| l == "arch-chroot /mnt pacman -Qkk simurvan-nvim");
        let added = seen.iter().position(|l| *l == add);
        assert!(checked.is_some() && added < checked, "{seen:?}");
    }

    #[test]
    fn step_9_installs_and_checks_the_yaru_icon_theme_from_the_medium() {
        // ADR 0236: the desktop's icon theme is an own package of the
        // medium, installed in the same transaction as simurvan (whose
        // GTK, GSettings and shell defaults name it) and checked file by
        // file like the others.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let add = seen
            .iter()
            .find(|l| l.starts_with("arch-chroot /mnt pacman -U --noconfirm --needed "))
            .cloned()
            .unwrap_or_default();
        let files: Vec<&str> = add
            .split(' ')
            .filter(|w| w.starts_with("/var/tmp/"))
            .collect();
        assert!(
            files.contains(&"/var/tmp/yaru-icon-theme-27.04.0-1-x86_64.pkg.tar.zst"),
            "{add}"
        );
        assert!(
            files.contains(&"/var/tmp/simurvan-0.0.1.r1.gabc-1-x86_64.pkg.tar.zst"),
            "{add}"
        );
        let checked = seen
            .iter()
            .position(|l| l == "arch-chroot /mnt pacman -Qkk yaru-icon-theme");
        let added = seen.iter().position(|l| *l == add);
        assert!(checked.is_some() && added < checked, "{seen:?}");
    }

    #[test]
    fn step_9_installs_and_checks_yay_from_the_medium() {
        // ADR 0362: yay, the terminal's AUR helper, is an own package of
        // the medium, installed with no network in the same transaction as
        // simurvan and checked file by file like the others.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let add = seen
            .iter()
            .find(|l| l.starts_with("arch-chroot /mnt pacman -U --noconfirm --needed "))
            .cloned()
            .unwrap_or_default();
        assert!(
            add.split(' ')
                .any(|w| w == "/var/tmp/yay-13.1.1-1-x86_64.pkg.tar.zst"),
            "{add}"
        );
        let checked = seen
            .iter()
            .position(|l| l == "arch-chroot /mnt pacman -Qkk yay");
        let added = seen.iter().position(|l| *l == add);
        assert!(checked.is_some() && added < checked, "{seen:?}");
    }

    #[test]
    fn step_9_installs_and_checks_simurvan_themes_from_the_medium() {
        // ADR 0401: the themes the desktop ships with are an own package of
        // the medium, installed with no network in the same transaction as
        // simurvan (which depends on it) and checked file by file.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let add = seen
            .iter()
            .find(|l| l.starts_with("arch-chroot /mnt pacman -U --noconfirm --needed "))
            .cloned()
            .unwrap_or_default();
        assert!(
            add.split(' ')
                .any(|w| w == "/var/tmp/simurvan-themes-0.2.0rc1-1-x86_64.pkg.tar.zst"),
            "{add}"
        );
        // simurvan- does not take simurvan-themes' file for simurvan's.
        assert!(
            add.split(' ')
                .any(|w| w == "/var/tmp/simurvan-0.0.1.r1.gabc-1-x86_64.pkg.tar.zst"),
            "{add}"
        );
        let checked = seen
            .iter()
            .position(|l| l == "arch-chroot /mnt pacman -Qkk simurvan-themes");
        let added = seen.iter().position(|l| *l == add);
        assert!(checked.is_some() && added < checked, "{seen:?}");
    }

    /// udev's whole queue held up by another device: the T2 Mac's applesmc
    /// probing the SMC's legacy ports for minutes (ADR 0068 harness,
    /// `apple-macbookpro16-1`: `error: Partition: udevadm failed (exit 1):
    /// Timed out while waiting for udev queue to empty.`).
    const QUEUE_STUCK: &str = "Timed out while waiting for udev queue to empty.";

    fn settle_install(
        s: Script,
    ) -> (
        tempfile::TempDir,
        Machine<Script>,
        Result<(), Error>,
        Vec<Event>,
    ) {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(
                t.path(),
                script_with(mounted(s, 7, "/dev/vda2", "/dev/vda1")),
                OWN_ESP,
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        (t, m, r, events)
    }

    #[test]
    fn a_udev_queue_another_device_holds_up_does_not_stop_the_partition_step() {
        let (_t, m, r, events) = settle_install(
            Script::default()
                .fail("udevadm settle", QUEUE_STUCK)
                .ok(
                    "lsblk -n -l -p -o PATH /dev/vda",
                    "/dev/vda\n/dev/vda1\n/dev/vda2\n",
                )
                .ok("udevadm wait", ""),
        );
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(
            in_order(pos("partprobe /dev/vda"), pos("udevadm settle")),
            "{seen:?}"
        );
        // The disk's own devices, then formatting: never before udev read them.
        let wait = pos("udevadm wait --timeout=60 /dev/vda /dev/vda1 /dev/vda2");
        assert!(in_order(pos("udevadm settle"), wait), "{seen:?}");
        assert!(
            in_order(wait, pos("mkfs.fat -F 32 -n SIMURVAN /dev/vda1")),
            "{seen:?}"
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n) if n.contains("udev's queue did not empty") && n.contains("/dev/vda1"))),
            "{events:?}"
        );
    }

    #[test]
    fn a_disk_udev_never_reads_still_stops_the_partition_step_before_formatting() {
        let (_t, m, r, _) = settle_install(
            Script::default()
                .fail("udevadm settle", QUEUE_STUCK)
                .ok(
                    "lsblk -n -l -p -o PATH /dev/vda",
                    "/dev/vda\n/dev/vda1\n/dev/vda2\n",
                )
                .fail(
                    "udevadm wait",
                    "Timed out for waiting devices being initialized.",
                ),
        );
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[2]
                && message.contains("udev's queue did not empty (")
                && message.contains("Timed out while waiting for udev queue to empty")
                && message.contains("/dev/vda /dev/vda1 /dev/vda2 did not become ready")),
            "{r:?}"
        );
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("mkfs")));
    }

    #[test]
    fn the_finished_names_are_checked_when_udev_queue_is_held_up_at_the_end() {
        // The first settle (partition step) empties; the last one does not,
        // and lsblk shows the finished names: the install is done.
        let (_t, m, r, _) = settle_install(
            Script::default()
                .ok("udevadm settle", "")
                .fail("udevadm settle", QUEUE_STUCK)
                .ok("udevadm wait", "")
                .ok(
                    "lsblk -n -P -o PATH,PARTLABEL /dev/vda1 /dev/vda2",
                    "PATH=\"/dev/vda1\" PARTLABEL=\"Simurvan EFI\"\nPATH=\"/dev/vda2\" PARTLABEL=\"Simurvan\"\n",
                ),
        );
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c == "udevadm wait --timeout=60 /dev/vda1 /dev/vda2"),
            "{seen:?}"
        );
        // Still the unfinished names: udev has not read the change. The
        // names are on the disk and the install is finished: a note, not a
        // stop that would offer to install again (audit RX-IN-4).
        let (_t, _m, r, events) = settle_install(
            Script::default()
                .ok("udevadm settle", "")
                .fail("udevadm settle", QUEUE_STUCK)
                .ok("udevadm wait", "")
                .ok(
                    "lsblk -n -P -o PATH,PARTLABEL /dev/vda1 /dev/vda2",
                    "PATH=\"/dev/vda1\" PARTLABEL=\"Simurvan EFI (unfinished)\"\nPATH=\"/dev/vda2\" PARTLABEL=\"Simurvan\"\n",
                ),
        );
        assert!(r.is_ok(), "{r:?}");
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("finished names on the disk")
                    && n.contains("lsblk shows `Simurvan EFI (unfinished)` for /dev/vda1, not `Simurvan EFI`"))),
            "{events:?}"
        );
        assert_eq!(events.last(), Some(&Event::Done(11)));
    }

    /// Audit RX-IN-4: udev cannot be asked to read the finished names (or
    /// its queue never empties) after they are on the disk: the install is
    /// finished and says so, with a note.
    #[test]
    fn udev_failing_after_the_finished_names_still_finishes_the_install() {
        let (_t, _m, r, events) = settle_install(Script::default().fail(
            "udevadm trigger --action=change /dev/vda1 /dev/vda2",
            "Permission denied",
        ));
        assert!(r.is_ok(), "{r:?}");
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("finished names on the disk") && n.contains("Permission denied"))),
            "{events:?}"
        );
        assert_eq!(events.last(), Some(&Event::Done(11)));

        let (_t, _m, r, events) = settle_install(
            Script::default()
                .ok("udevadm settle", "")
                .fail("udevadm settle", QUEUE_STUCK)
                .fail(
                    "udevadm wait",
                    "Timed out for waiting devices being initialized.",
                ),
        );
        assert!(r.is_ok(), "{r:?}");
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("finished names on the disk") && n.contains("did not become ready"))),
            "{events:?}"
        );
    }

    #[test]
    #[allow(
        clippy::too_many_lines,
        reason = "one install, every step checked in order"
    )]
    fn a_whole_install_runs_every_step_in_order_and_leaves_a_verified_limine_setup() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        // Nothing touches the disk before the erase step, and the order holds.
        assert!(in_order(
            pos("wipefs -a -f /dev/vda"),
            pos("sgdisk --zap-all")
        ));
        assert!(in_order(
            pos("sgdisk --zap-all"),
            pos("sgdisk -n 1:1MiB:+1GiB")
        ));
        assert!(pos("mkfs.fat -F 32 -n SIMURVAN /dev/vda1").is_some());
        assert!(pos("mkfs.btrfs -f -L simurvan /dev/vda2").is_some());
        // The system as installed is kept as a snapshot, last, once verified.
        let factory = seen.iter().position(|c| {
            c.contains("snapper --no-dbus -c root create --description Simurvan as installed --userdata important=yes")
        });
        assert!(factory.is_some(), "{seen:?}");
        assert!(in_order(
            seen.iter().position(|c| c.contains("mkinitcpio -P")),
            factory
        ));
        assert!(in_order(
            pos("bash /usr/local/share/simurvan/packaging/pacman-fetch.sh"),
            pos("pacstrap -K /mnt")
        ));
        assert!(seen.iter().any(|c| c.starts_with(
            "efibootmgr --create --disk /dev/vda --part 1 --loader \\EFI\\simurvan\\BOOTX64.EFI"
        )));
        assert!(
            !seen.iter().any(|c| c.contains("secret")),
            "the password reached a command line"
        );
        assert!(!t.path().join("run/simurvan/install/pw").exists());
        // The keyboard: the console's, and the same on the login screen and
        // the desktop.
        let read = |p: &str| std::fs::read_to_string(t.path().join(p)).unwrap_or_default();
        assert_eq!(read("mnt/etc/vconsole.conf"), "KEYMAP=us\n");
        // The boot screen in the screen's own pixels (ADR 0083), shown only
        // for a passphrase (ADR 0180).
        assert_eq!(
            read("mnt/etc/plymouth/plymouthd.conf"),
            "[Daemon]\nTheme=simurvan\nShowDelay=30\nDeviceScale=1\n"
        );
        // ADR 0180: no root to open, no boot screen: no Plymouth in the
        // initramfs, plymouth.enable=0 and no splash on the command line.
        let hooks = read("mnt/etc/mkinitcpio.conf.d/simurvan.conf");
        assert!(
            hooks.contains("HOOKS=(base systemd autodetect ") && !hooks.contains("plymouth"),
            "{hooks}"
        );
        // Installed in UTC (the answers' default): US English alone (ADR 0078).
        assert!(read("mnt/etc/simurvan/keyboard.lua").contains("kb_layout = \"us\","));
        // The details view: each command as it starts, never the password
        // or its hash (openssl printed "$6$salt$hash" here).
        let details: Vec<&str> = events
            .iter()
            .filter_map(|e| match e {
                Event::Detail(d) => Some(d.as_str()),
                _ => None,
            })
            .collect();
        assert!(
            details
                .iter()
                .any(|d| d.starts_with("$ wipefs -a -f /dev/vda")),
            "{details:?}"
        );
        assert!(
            details.contains(&"$ arch-chroot /mnt chpasswd -e"),
            "{details:?}"
        );
        assert!(
            !details
                .iter()
                .any(|d| d.contains("secret") || d.contains("$6$")),
            "{details:?}"
        );
        // The new system: Limine config, two slots, fstab without ids.
        let tm = Machine {
            root: t.path().join("mnt"),
            exec: &m.exec,
            arch: simurvan_system::Arch::X86_64,
        };
        let cfg = simurvan_system::limine::read_config(&tm);
        assert!(
            cfg.as_ref().is_ok_and(|c| c.entries[0]
                .cmdline
                .starts_with("root=UUID=1234-uuid rw rootflags=subvol=@ quiet")
                && c.entries[0]
                    .cmdline
                    .split_whitespace()
                    .any(|w| w == "plymouth.enable=0")
                && !c.entries[0]
                    .cmdline
                    .split_whitespace()
                    .any(|w| w == "splash")),
            "{cfg:?}"
        );
        assert!(verify(&tm, "/mnt").is_empty(), "{:?}", verify(&tm, "/mnt"));
        // The medium's verdict went with the system (ADR 0025).
        let rec = std::fs::read_to_string(t.path().join("mnt/var/log/simurvan/medium.txt"))
            .unwrap_or_default();
        assert!(rec.starts_with("state=good\n"), "{rec}");
        assert!(
            rec.contains("# the install medium is as built: 12 files"),
            "{rec}"
        );
        // ADR 0023: Simurvan's look, and the other disk's system in the menu.
        assert!(cfg.as_ref().is_ok_and(|c| c.look && c.timeout == 5));
        assert!(cfg.as_ref().is_ok_and(|c| c.chains.len() == 1
            && c.chains[0].path
                == "guid(0f6a1d7c-2b3e-4c5d-8e9f-0a1b2c3d4e5f):/EFI/Microsoft/Boot/bootmgfw.efi"));
        assert!(seen.iter().any(|c| c
            == "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/simurvan/install/esp/1"));
        assert!(events.contains(&Event::Note(
            "Microsoft Boot Manager found: it will be in the boot menu".into()
        )));
        let fstab = std::fs::read_to_string(t.path().join("mnt/etc/fstab")).unwrap_or_default();
        assert!(!fstab.contains("subvolid"));
        assert_eq!(
            std::fs::read_to_string(t.path().join("etc/pacman.d/mirrorlist"))
                .unwrap_or_default()
                .lines()
                .next(),
            Some("Server = https://archive.archlinux.org/repos/2026/11/29/$repo/os/$arch")
        );
        assert_eq!(events.last(), Some(&Event::Done(11)));
        assert!(t.path().join("mnt/var/lib/simurvan/installed").exists());
    }

    /// IC-6 (ADR 0130): an aarch64 machine installs with aarch64's names
    /// from the architecture table, never `x86_64`'s: its root partition is
    /// typed as the 64-bit ARM root (8305), the limine package's
    /// BOOTAA64.EFI is what lands on both EFI paths and what the firmware
    /// entry starts, and no x86 microcode package is asked for. Before the
    /// table the install tagged the root 8304, asked pacstrap for
    /// intel-ucode and amd-ucode, and copied a BOOTX64.EFI the arm64 limine
    /// package does not have, so step 10 failed.
    #[test]
    fn an_aarch64_machine_installs_with_aarch64_names_from_the_table() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        std::fs::remove_file(t.path().join("mnt/usr/share/limine/BOOTX64.EFI"))
            .expect("drop the fixture's x86_64 binary");
        std::fs::write(
            t.path().join("mnt/usr/share/limine/BOOTAA64.EFI"),
            "limine-aa64",
        )
        .expect("the arm64 limine package's binary");
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), script(), OWN_ESP),
            arch: Arch::Aarch64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c.starts_with("sgdisk -n 1:1MiB:+1GiB") && c.contains(" -t 2:8305 ")),
            "{seen:?}"
        );
        assert!(!seen.iter().any(|c| c.contains("8304")), "{seen:?}");
        let pacstrap = seen
            .iter()
            .find(|c| c.starts_with("pacstrap -K /mnt"))
            .cloned()
            .unwrap_or_default();
        assert!(pacstrap.contains(" linux-firmware "), "{pacstrap}");
        assert!(
            !pacstrap.contains("intel-ucode") && !pacstrap.contains("amd-ucode"),
            "{pacstrap}"
        );
        assert!(
            seen.iter().any(|c| c.starts_with(
                "efibootmgr --create --disk /dev/vda --part 1 --loader \\EFI\\simurvan\\BOOTAA64.EFI"
            )),
            "{seen:?}"
        );
        let esp = t.path().join("mnt/boot");
        for f in ["EFI/simurvan/BOOTAA64.EFI", "EFI/BOOT/BOOTAA64.EFI"] {
            assert_eq!(
                std::fs::read_to_string(esp.join(f)).ok().as_deref(),
                Some("limine-aa64"),
                "{f}"
            );
        }
        for f in ["EFI/simurvan/BOOTX64.EFI", "EFI/BOOT/BOOTX64.EFI"] {
            assert!(!esp.join(f).exists(), "{f}");
        }
        let tm = Machine {
            root: t.path().join("mnt"),
            exec: &m.exec,
            arch: Arch::Aarch64,
        };
        assert!(verify(&tm, "/mnt").is_empty(), "{:?}", verify(&tm, "/mnt"));
    }

    /// IC-6: the package list keeps `x86_64`'s microcode exactly where it
    /// always stood (after the kernel's firmware, before the tools: pacstrap
    /// and the ISO's image get the same list as before the table), and an
    /// aarch64 list has none.
    #[test]
    fn microcode_follows_the_architecture_and_keeps_its_place_on_x86_64() {
        let x86 = package_list(Arch::X86_64, "");
        assert_eq!(
            x86[..9],
            [
                "base",
                "linux",
                "linux-firmware",
                "sof-firmware",
                "wireless-regdb",
                "intel-ucode",
                "amd-ucode",
                "btrfs-progs",
                "dosfstools"
            ]
        );
        let arm = package_list(Arch::Aarch64, "");
        assert!(!arm.iter().any(|p| p.ends_with("-ucode")), "{arm:?}");
        // Two microcode packages and the essential apps aarch64 does not
        // have yet (ADR 0233) are the whole difference.
        assert_eq!(
            arm.len() + 2 + simurvan_system::baseline::APPS_X86_64.len(),
            x86.len()
        );
        for app in simurvan_system::baseline::APPS_X86_64 {
            assert!(
                x86.iter().any(|p| p == app) && !arm.iter().any(|p| p == app),
                "{app}"
            );
        }
    }

    /// A whole install with the fixture's machine, `exec` wrapped so the
    /// firmware keeps the boot entry: its result, the commands and the events.
    fn whole_install(t: &Path, exec: Script) -> (Result<(), Error>, Vec<String>, Vec<Event>) {
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.to_owned(),
            exec: crate::firmware::keeps(t, exec, OWN_ESP),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        (r, m.exec.seen(), events)
    }

    #[test]
    fn beside_microsofts_boot_manager_the_hardware_clock_keeps_local_time() {
        // Audit IM-03, ADR 0062: the system Microsoft's boot manager starts
        // keeps the RTC in local time; a UTC RTC made its clock wrong by the
        // zone's offset.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let (r, seen, events) = whole_install(t.path(), script());
        assert!(r.is_ok(), "{r:?}");
        let pos = |p: &str| seen.iter().position(|c| c == p);
        let clock = pos("arch-chroot /mnt hwclock --systohc --localtime");
        assert!(clock.is_some(), "{seen:?}");
        assert!(!seen.iter().any(|c| c.contains("hwclock --systohc --utc")));
        // The boot manager was looked for before the clock was set.
        let looked =
            pos("mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1 /run/simurvan/install/esp/1");
        assert!(in_order(looked, clock), "{seen:?}");
        let adjtime = std::fs::read_to_string(t.path().join("mnt/etc/adjtime")).unwrap_or_default();
        assert_eq!(adjtime, "0.0 0 0.0\n0\nLOCAL\n");
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("Microsoft Boot Manager") && n.contains("local time"))),
            "{events:?}"
        );
    }

    #[test]
    fn without_microsofts_boot_manager_the_hardware_clock_stays_in_utc() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        // The other disk's EFI partition holds no Microsoft boot manager.
        std::fs::remove_dir_all(t.path().join("run/simurvan/install/esp/1/EFI"))
            .expect("remove the fixture's boot manager");
        let (r, seen, events) = whole_install(t.path(), script());
        assert!(r.is_ok(), "{r:?}");
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt hwclock --systohc --utc"),
            "{seen:?}"
        );
        assert!(!seen.iter().any(|c| c.contains("--localtime")), "{seen:?}");
        let adjtime = std::fs::read_to_string(t.path().join("mnt/etc/adjtime")).unwrap_or_default();
        assert_eq!(adjtime, "0.0 0 0.0\n0\nUTC\n");
        assert!(
            !events
                .iter()
                .any(|e| matches!(e, Event::Note(n) if n.contains("local time"))),
            "{events:?}"
        );
    }

    /// The Limine config the whole install wrote under `t`.
    fn installed_config(t: &Path) -> Option<simurvan_system::limine::Config> {
        let tm = Machine {
            root: t.join("mnt"),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        simurvan_system::limine::read_config(&tm).ok()
    }

    /// Audit IM-03, ADR 0062 decision 5: a search for other systems that
    /// fails is no "no other system here" kept to itself. The clock stays on
    /// UTC and the menu holds Simurvan alone, as before, and the install
    /// says so, with why and what puts it right.
    #[test]
    fn a_failed_search_for_other_systems_is_said_with_the_clock_on_utc() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script_with(
            mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1").fail(
                "lsblk -J -l -o PATH,PARTTYPE,PARTUUID,FSTYPE,MOUNTPOINTS",
                "lsblk: failed to access sysfs directory: /sys/dev/block",
            ),
        );
        let (r, seen, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt hwclock --systohc --utc"),
            "{seen:?}"
        );
        let adjtime = std::fs::read_to_string(t.path().join("mnt/etc/adjtime")).unwrap_or_default();
        assert_eq!(adjtime, "0.0 0 0.0\n0\nUTC\n");
        assert!(
            installed_config(t.path()).is_some_and(|c| c.chains.is_empty()),
            "{:?}",
            installed_config(t.path())
        );
        let note = events.iter().find_map(|e| match e {
            Event::Note(n) if n.contains("search for other systems") => Some(n.as_str()),
            _ => None,
        });
        assert!(
            note.is_some_and(|n| n.contains("failed")
                && n.contains("failed to access sysfs directory")
                && n.contains("UTC")
                && n.contains("boot menu")
                && n.contains("timedatectl set-local-rtc 1")
                && n.contains("simurvan boot config")),
            "{events:?}"
        );
    }

    /// Audit IM-03, ADR 0062 decision 5: an EFI partition that cannot be
    /// mounted for the look is still left out, and the install names it:
    /// a system on it is neither in the menu nor sets the clock.
    #[test]
    fn an_efi_partition_that_cannot_be_looked_into_is_named() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script_with(
            mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1").fail(
                "mount -t vfat -o ro,nosuid,nodev,noexec /dev/vdb1",
                "mount: /run/simurvan/install/esp/1: wrong fs type, bad option, bad superblock on /dev/vdb1",
            ),
        );
        let (r, seen, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt hwclock --systohc --utc"),
            "{seen:?}"
        );
        assert!(
            installed_config(t.path()).is_some_and(|c| c.chains.is_empty()),
            "{:?}",
            installed_config(t.path())
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("could not be looked into")
                    && n.contains("/dev/vdb1")
                    && n.contains("bad superblock")
                    && n.contains("boot menu")
                    && n.contains("UTC"))),
            "{events:?}"
        );
    }

    #[test]
    fn a_hardware_clock_that_cannot_be_set_is_a_note_and_the_install_finishes() {
        // Audit IM-04: some VMs and boards have no usable RTC; the clock
        // is not essential (timesyncd sets it), the erased disk is.
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script().fail(
            "arch-chroot /mnt hwclock",
            "hwclock: Cannot access the Hardware Clock via any known method.",
        );
        let (r, seen, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            seen.iter()
                .any(|c| c.starts_with("arch-chroot /mnt hwclock --systohc"))
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("hwclock") && n.contains("Cannot access the Hardware Clock"))),
            "{events:?}"
        );
        assert_eq!(events.last(), Some(&Event::Done(11)));
        assert!(t.path().join("mnt/var/lib/simurvan/installed").exists());
        // The chosen clock mode is written all the same.
        assert!(
            std::fs::read_to_string(t.path().join("mnt/etc/adjtime"))
                .is_ok_and(|a| a.ends_with("LOCAL\n"))
        );
    }

    /// The encrypted install into the free space beside another system on
    /// `/dev/nvme0n1`: its confirmed plan and the commands' answers, before
    /// the firmware is given a way to keep the boot entry.
    fn free_space_install(t: &Path) -> Option<(Confirmed, Script)> {
        setup(t);
        let mut disks = crate::disks::parse(
            r#"{"blockdevices":[{"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"NVMe","serial":"S","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null],
              "children":[{"path":"/dev/nvme0n1p1","type":"part","size":104857600,"fstype":"vfat","label":null,"mountpoints":[null]},
                          {"path":"/dev/nvme0n1p3","type":"part","size":468113686528,"fstype":"ntfs","label":"OtherOS","mountpoints":[null]}]}]}"#,
            None,
        )
        .unwrap_or_default();
        disks[0].table =
            crate::disks::parse_table(crate::disks::tests::DUAL_BOOT_TABLE, "/dev/nvme0n1").ok();
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: crate::answers::Install::Free,
            encrypt: true,
            passphrase: "correct horse battery".into(),
            fullname: "Saman Shirdel".into(),
            username: "saman".into(),
            password: "secret".into(),
            ..Answers::default()
        };
        let c = Plan::new(&disks, a)
            .and_then(|p| p.confirm("/dev/nvme0n1", crate::fake::live().path()));
        assert!(c.is_ok(), "{c:?}");
        let Ok(c) = c else { return None };
        crate::fake::virtio_keyboard(t);
        let exec = mounted(same_nvme(Script::default()), 7, "/dev/mapper/simurvan", "/dev/nvme0n1p5")
                .ok(
                    "arch-chroot /mnt lsinitcpio -l /boot/initramfs-linux.img",
                    "usr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_pci.ko.zst\nusr/lib/modules/6.17.9-arch1-1/kernel/drivers/virtio/virtio_input.ko.zst\n",
                )
                .ok(
                    "bsdtar -xOf",
                    "Server = https://archive.archlinux.org/repos/2026/11/29/$repo/os/$arch\n",
                )
                .ok("sfdisk --json /dev/nvme0n1", DUAL_BOOT_TABLE)
                .ok(
                    "lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL /dev/nvme0n1",
                    concat!(
                        "PATH=\"/dev/nvme0n1\" TYPE=\"disk\" PARTN=\"\" PARTLABEL=\"\"\n",
                        "PATH=\"/dev/nvme0n1p1\" TYPE=\"part\" PARTN=\"1\" PARTLABEL=\"EFI system partition\"\n",
                        "PATH=\"/dev/nvme0n1p2\" TYPE=\"part\" PARTN=\"2\" PARTLABEL=\"Microsoft reserved partition\"\n",
                        "PATH=\"/dev/nvme0n1p3\" TYPE=\"part\" PARTN=\"3\" PARTLABEL=\"Basic data partition\"\n",
                        "PATH=\"/dev/nvme0n1p4\" TYPE=\"part\" PARTN=\"4\" PARTLABEL=\"Recovery\"\n",
                        "PATH=\"/dev/nvme0n1p5\" TYPE=\"part\" PARTN=\"5\" PARTLABEL=\"Simurvan EFI (unfinished)\"\n",
                        "PATH=\"/dev/nvme0n1p6\" TYPE=\"part\" PARTN=\"6\" PARTLABEL=\"Simurvan (unfinished)\"\n",
                    ),
                )
                .ok("genfstab", FSTAB)
                .ok("openssl passwd -6", "$6$salt$hash\n")
                .ok("blkid -s PARTUUID", "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee\n")
                .ok("blkid -s UUID -o value /dev/mapper/simurvan", "fs-uuid\n")
                .ok("blkid -s UUID -o value /dev/nvme0n1p6", "luks-uuid\n")
                .lenient();
        Some((c, exec))
    }

    /// The free-space encrypted install on a machine with `mem_kib` of
    /// memory whose `luksDump` answers `dump`: its commands and notes.
    fn encrypted_install_on(mem_kib: u64, dump: &'static str) -> (Vec<String>, Vec<String>) {
        let t = tempfile::tempdir().expect("temp dir");
        let (c, exec) = free_space_install(t.path()).expect("fixture plan");
        assert!(std::fs::create_dir_all(t.path().join("proc")).is_ok());
        assert!(
            std::fs::write(
                t.path().join("proc/meminfo"),
                format!("MemTotal:       {mem_kib} kB\nMemFree:          65536 kB\n"),
            )
            .is_ok()
        );
        let exec = exec.respond("cryptsetup luksDump", move |_| dump.to_owned());
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), exec, "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut notes = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| {
            if let Event::Note(n) = e {
                notes.push(n);
            }
        });
        assert!(r.is_ok(), "{r:?}");
        (m.exec.seen(), notes)
    }

    const DUMP_1G: &str = r#"{"keyslots":{"0":{"type":"luks2","kdf":{"type":"argon2id","time":4,"memory":1048576,"cpus":4}},"1":{"type":"luks2","kdf":{"type":"pbkdf2","hash":"sha256","iterations":1000}}}}"#;
    const DUMP_LOW: &str = r#"{"keyslots":{"0":{"type":"luks2","kdf":{"type":"argon2id","time":4,"memory":131072,"cpus":2}}}}"#;

    #[test]
    fn the_passphrase_slot_asks_one_gib_of_memory_whatever_is_free_during_the_install() {
        let (seen, notes) = encrypted_install_on(16_318_352, DUMP_1G);
        assert!(
            seen.iter().any(|c| c.starts_with(
                "cryptsetup luksFormat --type luks2 --batch-mode --pbkdf argon2id --pbkdf-memory 1048576 --label Simurvan --key-file "
            )),
            "{seen:?}"
        );
        assert!(
            notes.iter().any(|n| n
                == "encryption: the passphrase's key slot takes 1024 MiB, 4 passes and 4 threads to open (argon2id; 1024 MiB asked)"),
            "{notes:?}"
        );
    }

    #[test]
    fn a_small_machine_asks_half_its_memory_and_a_lowered_cost_is_logged() {
        let (seen, notes) = encrypted_install_on(2_000_000, DUMP_LOW);
        assert!(
            seen.iter()
                .any(|c| c.contains("--pbkdf argon2id --pbkdf-memory 1000000 --label")),
            "{seen:?}"
        );
        assert!(
            notes.iter().any(|n| n
                == "encryption: the passphrase's key slot takes 128 MiB, 4 passes and 2 threads to open (argon2id; 976 MiB asked); cryptsetup took less, for its time limit or the free memory"),
            "{notes:?}"
        );
    }

    #[test]
    #[allow(clippy::too_many_lines, reason = "one install, checked end to end")]
    fn a_free_space_encrypted_install_writes_only_inside_the_gap() {
        let t = tempfile::tempdir().expect("temp dir");
        let (c, exec) = free_space_install(t.path()).expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(t.path(), exec, "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        // Nothing erased; the two partitions inside the gap, numbers 5 and 6.
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("wipefs") || c.contains("--zap-all")),
            "{seen:?}"
        );
        assert!(seen.iter().any(|c| c
            == "sgdisk -n 5:914524160:916621311 -t 5:ef00 -c 5:Simurvan EFI (unfinished) -n 6:916621312:998166527 -t 6:8304 -c 6:Simurvan (unfinished) /dev/nvme0n1"), "{seen:?}");
        // ADR 0054: the finished names are the install's last disk write,
        // after the installed mark and the factory snapshot are synced.
        let pos = |p: &str| seen.iter().rposition(|c| c.starts_with(p));
        let renamed = pos("sgdisk -c 5:Simurvan EFI -c 6:Simurvan /dev/nvme0n1");
        assert!(renamed.is_some(), "{seen:?}");
        assert!(
            in_order(pos("arch-chroot /mnt snapper"), renamed),
            "{seen:?}"
        );
        assert!(in_order(pos("sync"), renamed), "{seen:?}");
        assert_eq!(
            seen.iter()
                .skip(renamed.unwrap_or(0) + 1)
                .collect::<Vec<_>>(),
            [
                "udevadm trigger --action=change /dev/nvme0n1p5 /dev/nvme0n1p6",
                "udevadm settle"
            ],
            "{seen:?}"
        );
        assert!(
            seen.iter()
                .any(|c| c == "mkfs.fat -F 32 -n SIMURVAN /dev/nvme0n1p5")
        );
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("mkfs") && (c.contains("p1") || c.contains("p3")))
        );
        // LUKS2 from a key file that is gone afterwards; btrfs inside.
        assert!(
            seen.iter().any(|c| c.starts_with(
                "cryptsetup luksFormat --type luks2 --batch-mode --pbkdf argon2id --label Simurvan --key-file "
            ) && c.ends_with("/run/simurvan/install/luks-key /dev/nvme0n1p6"))
        );
        // The recovery key: a second slot, from a file only the live
        // system's tmpfs holds, never on a command line.
        assert!(
            seen.iter().any(|c| c.starts_with(
                "cryptsetup luksAddKey --batch-mode --pbkdf pbkdf2 --iter-time 200 --key-file "
            ) && c.ends_with(
                &("/dev/nvme0n1p6 ".to_owned()
                    + &t.path().join("run/simurvan/recovery-key").to_string_lossy())
            )),
            "{seen:?}"
        );
        let rk =
            std::fs::read_to_string(t.path().join("run/simurvan/recovery-key")).unwrap_or_default();
        assert_eq!(rk.len(), 8 * 6 + 7, "{rk}");
        assert!(
            rk.split('-')
                .all(|g| g.len() == 6 && g.bytes().all(|b| b.is_ascii_digit()))
        );
        assert!(
            !seen.iter().any(|c| c.contains(&rk)),
            "the recovery key reached a command line"
        );
        assert!(
            seen.iter()
                .any(|c| c.starts_with("cryptsetup open --key-file ")
                    && c.ends_with("/run/simurvan/install/luks-key /dev/nvme0n1p6 simurvan"))
        );
        assert!(
            seen.iter()
                .any(|c| c == "mkfs.btrfs -f -L simurvan /dev/mapper/simurvan")
        );
        assert!(!t.path().join("run/simurvan/install/luks-key").exists());
        for secret in ["correct horse", "secret"] {
            assert!(
                !seen.iter().any(|c| c.contains(secret)),
                "{secret} reached a command line"
            );
        }
        // The initramfs opens it, Limine boots it, the firmware entry is ours.
        let hooks =
            std::fs::read_to_string(t.path().join("mnt/etc/mkinitcpio.conf.d/simurvan.conf"))
                .unwrap_or_default();
        assert!(
            hooks.contains("block sd-encrypt filesystems") && hooks.contains("systemd plymouth")
        );
        // The keyboard's modules (ADR 0033), written before the image is
        // built and checked in it afterwards.
        let input = std::fs::read_to_string(
            t.path()
                .join("mnt/etc/mkinitcpio.conf.d/simurvan-input.conf"),
        )
        .unwrap_or_default();
        assert!(
            input.contains("for _simurvan_kbd in virtio_input virtio_pci; do")
                && !input
                    .lines()
                    .any(|l| !l.starts_with('#') && l.contains('?')),
            "{input}"
        );
        let built = seen.iter().position(|c| c.ends_with("mkinitcpio -P"));
        let checked = seen
            .iter()
            .position(|c| c.contains("lsinitcpio -l /boot/initramfs-linux.img"));
        assert!(built.is_some() && checked > built, "{seen:?}");
        let tm = Machine {
            root: t.path().join("mnt"),
            exec: &m.exec,
            arch: simurvan_system::Arch::X86_64,
        };
        let cfg = simurvan_system::limine::read_config(&tm);
        assert!(cfg.as_ref().is_ok_and(|c| c.entries.iter().all(|e| e.cmdline.starts_with(
            "rd.luks.name=luks-uuid=simurvan rd.luks.options=tries=0 root=/dev/mapper/simurvan rw rootflags=subvol=@ quiet "
        ) && e.cmdline.split_whitespace().any(|w| w == "splash") && !e.cmdline.contains("plymouth.enable=0"))), "{cfg:?}");
        assert!(seen.iter().any(|c| c.starts_with(
            "efibootmgr --create --disk /dev/nvme0n1 --part 5 --loader \\EFI\\simurvan\\BOOTX64.EFI"
        )));
        assert!(
            seen.iter()
                .any(|c| c.contains("useradd -m -G wheel -s /bin/bash -c Saman Shirdel saman"))
        );
    }

    /// Audit RX-IN-3: step 11 fails (here the factory snapshot, after the
    /// check and the mark): the firmware's boot list is not touched, so the
    /// machine starts what it started before, not an install that stopped.
    #[test]
    fn a_failed_last_step_leaves_the_firmware_starting_what_it_started_before() {
        let t = tempfile::tempdir().expect("temp dir");
        let (c, exec) = free_space_install(t.path()).expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: crate::firmware::keeps(
                t.path(),
                exec.fail(
                    "arch-chroot /mnt snapper --no-dbus -c root create --description",
                    "Input/output error",
                ),
                "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            r.as_ref().is_err_and(|e| e.to_string().contains(STEPS[11])),
            "{r:?}"
        );
        let seen = m.exec.seen();
        assert!(
            !seen.iter().any(|c| c.starts_with("efibootmgr")),
            "{seen:?}"
        );
    }

    #[test]
    fn a_refused_boot_entry_beside_another_system_still_finishes_the_install() {
        // Audit IM-01: the firmware refuses the entry (a full variable
        // store). The install still makes its first kernel copy, writes
        // the hardware record, checks, syncs, marks itself installed and
        // takes the factory snapshot; the refusal is a note.
        let t = tempfile::tempdir().expect("temp dir");
        let (c, exec) = free_space_install(t.path()).expect("fixture plan");
        // Readable firmware variables with an empty boot list, and an
        // efibootmgr that cannot write the entry.
        crate::firmware::tests::order(t.path(), &[]);
        let m = Machine {
            root: t.path().to_owned(),
            exec: exec.fail("efibootmgr --create", "No space left on device"),
            arch: simurvan_system::Arch::X86_64,
        };
        let mut events = Vec::new();
        let r = install(&m, &Env::default(), &c, &mut |e| events.push(e));
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        assert!(
            seen.iter().any(|c| c.starts_with("efibootmgr --create")),
            "{seen:?}"
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("kept no boot entry")
                    && n.contains("No space left on device")
                    && n.contains("other system is untouched")
                    && n.contains("\\EFI\\simurvan\\BOOTX64.EFI"))),
            "{events:?}"
        );
        assert!(
            seen.iter()
                .any(|c| c == "arch-chroot /mnt simurvan boot backup"),
            "{seen:?}"
        );
        assert!(
            t.path()
                .join("mnt/var/lib/simurvan/hardware-plan.json")
                .exists()
        );
        assert!(t.path().join("mnt/var/lib/simurvan/installed").exists());
        assert!(
            seen.iter()
                .any(|c| c.starts_with("arch-chroot /mnt snapper")
                    && c.contains(" create ")
                    && c.contains(simurvan_system::snapper::FACTORY)),
            "{seen:?}"
        );
        assert!(
            seen.iter()
                .any(|c| c == "sgdisk -c 5:Simurvan EFI -c 6:Simurvan /dev/nvme0n1"),
            "{seen:?}"
        );
        assert_eq!(events.last(), Some(&Event::Done(11)));
    }

    #[test]
    fn an_unfinished_free_space_install_is_removed_before_the_new_one() {
        let json = crate::disks::tests::DUAL_BOOT_TABLE.replace(
            r#"{"node":"/dev/nvme0n1p4""#,
            r#"{"node":"/dev/nvme0n1p5","start":914524160,"size":2097152,"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","name":"Simurvan EFI (unfinished)"},
        {"node":"/dev/nvme0n1p4""#,
        );
        let mut disks = crate::disks::parse(
            r#"{"blockdevices":[{"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"NVMe","serial":"S","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#,
            None,
        )
        .unwrap_or_default();
        disks[0].table = crate::disks::parse_table(&json, "/dev/nvme0n1").ok();
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: crate::answers::Install::Free,
            username: "saman".into(),
            password: "x".into(),
            ..Answers::default()
        };
        let p = Plan::new(&disks, a);
        assert!(
            matches!(&p, Ok(p) if matches!(&p.target, Target::Free { reclaim, esp: 5, root: 6, .. } if reclaim == &[5])),
            "{p:?}"
        );
        let c = p
            .and_then(|p| p.confirm("/dev/nvme0n1", crate::fake::live().path()))
            .expect("fixture plan");
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .ok("sfdisk --json /dev/nvme0n1", &json)
                .fail("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL", "gone")
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        let seen = m.exec.seen();
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(in_order(
            pos("sgdisk -d 5 /dev/nvme0n1"),
            pos("sgdisk -n 5:")
        ));
        // The new partitions could not be found: stop before formatting.
        assert!(matches!(r, Err(Error::Step { step, .. }) if step == STEPS[2]));
        assert!(!seen.iter().any(|c| c.starts_with("mkfs")));
    }

    /// Audit IH-01: *Run again* reuses the confirmed plan. A free-space run
    /// that failed after step 2 left its two partitions in the gap; the
    /// second run removes them (by their unfinished names, inside the gap)
    /// before step 2 makes them again, and never touches anything else.
    #[test]
    fn run_again_after_a_failed_free_space_install_removes_its_own_partitions_first() {
        let t = tempfile::tempdir();
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        setup(t.path());
        let mut disks = crate::disks::parse(
            r#"{"blockdevices":[{"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"NVMe","serial":"S","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#,
            None,
        )
        .unwrap_or_default();
        disks[0].table =
            crate::disks::parse_table(crate::disks::tests::DUAL_BOOT_TABLE, "/dev/nvme0n1").ok();
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: crate::answers::Install::Free,
            username: "saman".into(),
            password: "x".into(),
            ..Answers::default()
        };
        let c = Plan::new(&disks, a)
            .and_then(|p| p.confirm("/dev/nvme0n1", crate::fake::live().path()));
        assert!(c.is_ok(), "{c:?}");
        let Ok(c) = c else { return };
        let target = c.plan().target.clone();
        assert!(
            matches!(
                target,
                Target::Free {
                    esp: 5,
                    root: 6,
                    ..
                }
            ),
            "{target:?}"
        );
        let Target::Free { gap, reclaim, .. } = target else {
            return;
        };
        assert!(reclaim.is_empty(), "{reclaim:?}");
        let lsblk = concat!(
            "PATH=\"/dev/nvme0n1\" TYPE=\"disk\" PARTN=\"\" PARTLABEL=\"\"\n",
            "PATH=\"/dev/nvme0n1p5\" TYPE=\"part\" PARTN=\"5\" PARTLABEL=\"Simurvan EFI (unfinished)\"\n",
            "PATH=\"/dev/nvme0n1p6\" TYPE=\"part\" PARTN=\"6\" PARTLABEL=\"Simurvan (unfinished)\"\n",
        );
        // Run 1: the partitions are made, then mkfs fails.
        let m = x86_64_at(
            t.path(),
            same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .ok("sfdisk --json /dev/nvme0n1", DUAL_BOOT_TABLE)
                .ok("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL", lsblk)
                .fail("mkfs.fat", "mkfs.fat: unable to open /dev/nvme0n1p5")
                .lenient(),
        );
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(r, Err(Error::Step { step, .. }) if step == STEPS[3]),
            "{r:?}"
        );
        // Run 2: the disk now has them, in the gap; an unfinished partition
        // outside the gap (another disk's leftovers moved here, say) stays.
        let esp_end = gap.start + crate::plan::ESP_SIZE / gap.sector - 1;
        let table = crate::disks::tests::DUAL_BOOT_TABLE.replace(
            r#"{"node":"/dev/nvme0n1p4""#,
            &format!(
                r#"{{"node":"/dev/nvme0n1p5","start":{},"size":{},"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","name":"Simurvan EFI (unfinished)"}},
        {{"node":"/dev/nvme0n1p6","start":{},"size":{},"type":"4F68BCE3-E8CD-4DB1-96E7-FBCAF984B709","name":"Simurvan (unfinished)"}},
        {{"node":"/dev/nvme0n1p4""#,
                gap.start,
                esp_end + 1 - gap.start,
                esp_end + 1,
                gap.end - esp_end,
            ),
        );
        assert!(
            crate::disks::parse_table(&table, "/dev/nvme0n1").is_ok_and(|t| t.reclaim == [5, 6]),
            "{table}"
        );
        let m = x86_64_at(
            t.path(),
            same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .ok("sfdisk --json /dev/nvme0n1", &table)
                .ok("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL", lsblk)
                .fail("mkfs.fat", "stop here")
                .lenient(),
        );
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        let seen = m.exec.seen();
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(pos("sgdisk -d 5 /dev/nvme0n1").is_some(), "{seen:#?}");
        assert!(pos("sgdisk -d 6 /dev/nvme0n1").is_some(), "{seen:#?}");
        assert!(pos("sgdisk -d 5 /dev/nvme0n1") < pos("sgdisk -n 5:"));
        assert!(pos("sgdisk -d 6 /dev/nvme0n1") < pos("sgdisk -n 5:"));
        // Nothing of the other system's (1 to 4) is ever deleted.
        assert!(
            !seen.iter().any(|c| ["1", "2", "3", "4"]
                .iter()
                .any(|n| c == &format!("sgdisk -d {n} /dev/nvme0n1"))),
            "{seen:#?}"
        );
        // It got past step 2 this time: it stopped where this run was told to.
        assert!(
            matches!(r, Err(Error::Step { step, .. }) if step == STEPS[3]),
            "{r:?}"
        );
    }

    /// A confirmed free-space plan beside another system, made from `table` as
    /// the installer read it at startup.
    fn free_plan_from(table: &str) -> Option<Confirmed> {
        let mut disks = crate::disks::parse(
            r#"{"blockdevices":[{"path":"/dev/nvme0n1","type":"disk","size":512110190592,"model":"NVMe","serial":"S","tran":"nvme","rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}]}"#,
            None,
        )
        .unwrap_or_default();
        disks[0].table = crate::disks::parse_table(table, "/dev/nvme0n1").ok();
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: crate::answers::Install::Free,
            username: "saman".into(),
            password: "x".into(),
            ..Answers::default()
        };
        let c = Plan::new(&disks, a)
            .and_then(|p| p.confirm("/dev/nvme0n1", crate::fake::live().path()));
        assert!(c.is_ok(), "{c:?}");
        c.ok()
    }

    /// The unfinished ESP the plan was made with, as partition 5 in the
    /// gap beside the other system.
    fn with_unfinished_esp() -> String {
        crate::disks::tests::DUAL_BOOT_TABLE.replace(
            r#"{"node":"/dev/nvme0n1p4""#,
            r#"{"node":"/dev/nvme0n1p5","start":914524160,"size":2097152,"type":"C12A7328-F81F-11D2-BA4B-00A0C93EC93B","name":"Simurvan EFI (unfinished)"},
        {"node":"/dev/nvme0n1p4""#,
        )
    }

    /// Audit IC-2: partition 5 was Simurvan's unfinished ESP when the plan
    /// was made; by step 1 something else holds number 5 (another tool, a
    /// second installer on another console). Step 1 decides from the table
    /// it reads then, so number 5 is not deleted.
    #[test]
    fn a_partition_number_that_changed_since_the_plan_is_not_deleted() {
        let Some(c) = free_plan_from(&with_unfinished_esp()) else {
            return;
        };
        assert!(
            matches!(&c.plan().target, Target::Free { reclaim, .. } if reclaim == &[5]),
            "{:?}",
            c.plan().target
        );
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let now = with_unfinished_esp().replace(
            r#""name":"Simurvan EFI (unfinished)""#,
            r#""name":"Linux filesystem""#,
        );
        let m = Machine {
            root: t.path().to_owned(),
            exec: same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .ok("sfdisk --json /dev/nvme0n1", &now)
                .fail("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL", "stop here")
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let _ = install(&m, &Env::default(), &c, &mut |_| {});
        let seen = m.exec.seen();
        assert!(
            !seen.iter().any(|c| c.starts_with("sgdisk -d")),
            "{seen:#?}"
        );
    }

    /// Audit IC-2: when step 1 cannot read the partition table, it cannot
    /// tell what a number names now, so it deletes nothing and stops.
    #[test]
    fn an_unreadable_table_deletes_nothing_and_stops() {
        let Some(c) = free_plan_from(&with_unfinished_esp()) else {
            return;
        };
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .fail(
                    "sfdisk --json /dev/nvme0n1",
                    "sfdisk: cannot open /dev/nvme0n1",
                )
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        let seen = m.exec.seen();
        assert!(!seen.iter().any(|c| c.starts_with("sgdisk")), "{seen:#?}");
        assert!(
            matches!(&r, Err(Error::Step { step, .. }) if *step == STEPS[1]),
            "{r:?}"
        );
    }

    /// Audit IC-2: an unfinished Simurvan partition in another gap than the
    /// chosen one is never removed ("nothing outside it is written").
    #[test]
    fn an_unfinished_partition_in_another_gap_is_kept() {
        let table = crate::disks::tests::LEFTOVER_OUTSIDE_THE_GAP;
        let Some(c) = free_plan_from(table) else {
            return;
        };
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let m = Machine {
            root: t.path().to_owned(),
            exec: same_nvme(Script::default())
                .ok("bsdtar -xOf", "Server = https://x/$repo/os/$arch\n")
                .ok("sfdisk --json /dev/nvme0n1", table)
                .fail("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL", "stop here")
                .lenient(),
            arch: simurvan_system::Arch::X86_64,
        };
        let _ = install(&m, &Env::default(), &c, &mut |_| {});
        let seen = m.exec.seen();
        assert!(
            !seen.iter().any(|c| c.starts_with("sgdisk -d")),
            "{seen:#?}"
        );
        assert!(
            !seen.iter().any(|c| c.starts_with("sgdisk -n 5:")),
            "{seen:#?}"
        );
    }

    /// Audit IC-2: only the table read at step 1 decides, and only an
    /// unfinished partition wholly inside the gap goes; a finished one
    /// beside it never does.
    #[test]
    fn a_leftover_outside_the_gap_is_never_removed() {
        let gap = crate::disks::Gap {
            start: 1_000_000,
            end: 2_000_000,
            sector: 512,
        };
        let table = r#"{"partitiontable":{"label":"gpt","sectorsize":512,"firstlba":2048,"lastlba":3000000,"partitions":[
            {"node":"/dev/vda1","start":2048,"size":500000,"name":"Simurvan (unfinished)"},
            {"node":"/dev/vda2","start":1000000,"size":1000001,"name":"Simurvan (unfinished)"},
            {"node":"/dev/vda3","start":2000001,"size":1000,"name":"Simurvan EFI"}]}}"#;
        let m = Machine {
            root: std::path::PathBuf::from("/nonexistent"),
            exec: Script::default().ok("sfdisk --json /dev/vda", table),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = free_space_leftovers(&m, "/dev/vda", &gap);
        assert!(matches!(&r, Ok(v) if v == &[2]), "{r:?}");
        // The table cannot be read: nothing, and the step stops.
        let m = Machine {
            root: std::path::PathBuf::from("/nonexistent"),
            exec: Script::default().fail("sfdisk", "no"),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = free_space_leftovers(&m, "/dev/vda", &gap);
        assert!(
            matches!(&r, Err(Error::Step { step, .. }) if *step == STEPS[1]),
            "{r:?}"
        );
        let m = Machine {
            root: std::path::PathBuf::from("/nonexistent"),
            exec: Script::default().ok("sfdisk --json /dev/vda", "not json"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(free_space_leftovers(&m, "/dev/vda", &gap).is_err());
    }

    fn lsblk_rows(rows: &[(&str, &str, &str)]) -> String {
        use std::fmt::Write;
        rows.iter()
            .fold(String::new(), |mut out, (path, n, label)| {
                let _ = writeln!(
                    out,
                    "PATH=\"{path}\" TYPE=\"part\" PARTN=\"{n}\" PARTLABEL=\"{label}\""
                );
                out
            })
    }

    fn named(out: &str, esp: u32, root: u32) -> Result<(String, String), Error> {
        let m = Machine {
            root: std::path::PathBuf::from("/"),
            exec: Script::default().ok("lsblk -n -P -p -o PATH,TYPE,PARTN,PARTLABEL /dev/sda", out),
            arch: simurvan_system::Arch::X86_64,
        };
        named_partitions(&m, "/dev/sda", esp, root)
    }

    #[test]
    fn the_new_partitions_are_found_by_number_on_a_disk_with_ten_or_more() {
        // `lsblk -l` padded PATH here ("/dev/sda9  part"), and the old
        // split on single spaces read an empty TYPE: the install stopped
        // after the table was written.
        let out = format!(
            "PATH=\"/dev/sda\" TYPE=\"disk\" PARTN=\"\" PARTLABEL=\"\"\n{}",
            lsblk_rows(&[
                ("/dev/sda9", "9", "OtherOS"),
                ("/dev/sda10", "10", "Simurvan EFI (unfinished)"),
                ("/dev/sda11", "11", "Simurvan (unfinished)"),
                ("/dev/sda12", "12", "Simurvan"),
            ])
        );
        let r = named(&out, 10, 11);
        assert!(
            matches!(&r, Ok((e, r)) if e == "/dev/sda10" && r == "/dev/sda11"),
            "{r:?}"
        );
    }

    #[test]
    fn the_new_partitions_must_carry_their_unfinished_names() {
        // A finished install's partition at the planned number is never
        // taken for the new one: nothing is formatted.
        let out = lsblk_rows(&[
            ("/dev/sda5", "5", "Simurvan EFI"),
            ("/dev/sda6", "6", "Simurvan (unfinished)"),
        ]);
        let r = named(&out, 5, 6);
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[2] && message.contains("partition 5 of /dev/sda is named `Simurvan EFI`")),
            "{r:?}"
        );
        // Missing, or found twice (a stale udev view): stop.
        let r = named(
            &lsblk_rows(&[("/dev/sda5", "5", "Simurvan EFI (unfinished)")]),
            5,
            6,
        );
        assert!(
            matches!(&r, Err(Error::Step { message, .. }) if message.contains("one partition 6") && message.contains("it has 0")),
            "{r:?}"
        );
    }

    #[test]
    fn lsblk_pairs_keep_empty_values_spaces_and_escapes() {
        assert_eq!(
            lsblk_pairs(
                r#"PATH="/dev/sda1" TYPE="part" PARTN="" PARTLABEL="My \x22disk\x22 a\x5cb""#
            ),
            [
                ("PATH".to_owned(), "/dev/sda1".to_owned()),
                ("TYPE".to_owned(), "part".to_owned()),
                ("PARTN".to_owned(), String::new()),
                ("PARTLABEL".to_owned(), "My \"disk\" a\\b".to_owned()),
            ]
        );
        assert_eq!(
            lsblk_pairs(r#"PATH="/dev/sda1" TYPE="unterminated"#).len(),
            1
        );
        assert_eq!(lsblk_pairs(""), Vec::<(String, String)>::new());
        assert_eq!(unescape_lsblk(r"\xZZ\x4"), r"\xZZ\x4");
    }

    #[test]
    fn a_failing_step_stops_the_install_and_names_the_step() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script().fail(
                "pacstrap",
                "error: failed to commit transaction (No space left on device)",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[6] && message.contains("No space left")),
            "{r:?}"
        );
        assert!(
            !m.exec.seen().iter().any(|c| c.contains("useradd")),
            "went on after the failure"
        );
        assert!(!t.path().join("mnt/var/lib/simurvan/installed").exists());
    }

    /// ADR 0027 decision 2: the journal holds exactly the one line of
    /// steps, then `installed`, and goes into the new system.
    #[test]
    fn the_journal_is_the_whole_line_of_steps_and_is_kept() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let live = std::fs::read_to_string(t.path().join("run/simurvan/install.jsonl"))
            .unwrap_or_default();
        let kept = std::fs::read_to_string(t.path().join("mnt/var/log/simurvan/install.jsonl"))
            .unwrap_or_default();
        assert_eq!(live, kept);
        let got: Vec<_> = crate::events::parse(&live)
            .unwrap_or_default()
            .into_iter()
            .filter(|(e, _)| e != "note")
            .collect();
        let mut want = Vec::new();
        for i in 0..STEPS.len() {
            want.push(("start".to_owned(), Some(i)));
            want.push(("done".to_owned(), Some(i)));
        }
        want.push(("installed".to_owned(), None));
        assert_eq!(got, want);
    }

    /// A failed step is the journal's last line, naming the step.
    #[test]
    fn a_failed_step_ends_the_journal() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script().fail("pacstrap", "No space left on device"),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(install(&m, &Env::default(), &c, &mut |_| {}).is_err());
        let live = std::fs::read_to_string(t.path().join("run/simurvan/install.jsonl"))
            .unwrap_or_default();
        let got = crate::events::parse(&live).unwrap_or_default();
        assert_eq!(got.last(), Some(&("failed".to_owned(), Some(6))), "{live}");
        assert!(!got.iter().any(|(e, _)| e == "out-of-order"), "{live}");
        assert!(live.contains("No space left"), "{live}");
    }

    /// A refused medium is one `refused` line and nothing else.
    #[test]
    fn a_refused_install_is_one_line() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        assert!(
            std::fs::write(
                t.path().join("run/simurvan/medium"),
                "state=bad\nfile=arch/x86_64/airootfs.sfs\ndetail=is not as built\n"
            )
            .is_ok()
        );
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: Script::default(),
            arch: simurvan_system::Arch::X86_64,
        };
        assert!(install(&m, &Env::default(), &c, &mut |_| {}).is_err());
        let live = std::fs::read_to_string(t.path().join("run/simurvan/install.jsonl"))
            .unwrap_or_default();
        assert_eq!(
            crate::events::parse(&live).unwrap_or_default(),
            vec![("refused".to_owned(), None)]
        );
    }

    #[test]
    fn a_lost_mount_stops_the_install_before_it_writes_into_the_live_system() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        // Steps 5 and 6 find the target; then its EFI partition is gone.
        let s = mounted(Script::default(), 2, "/dev/vda2", "/dev/vda1").ok(
            "findmnt -n -l -o TARGET,SOURCE",
            "/ airootfs\n/mnt /dev/vda2[/@]\n",
        );
        let m = Machine {
            root: t.path().to_owned(),
            exec: script_with(s),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[7]
                && message.contains("/mnt/boot is no longer /dev/vda1")
                && message.contains("mounted there: nothing")),
            "{r:?}"
        );
        let seen = m.exec.seen();
        assert!(
            !seen
                .iter()
                .any(|c| c.contains("useradd") || c.contains("arch-chroot")),
            "{seen:?}"
        );
        assert!(!t.path().join("mnt/var/lib/simurvan/installed").exists());
        // The root replaced by something else (the live system's RAM).
        let s = mounted(Script::default(), 1, "/dev/vda2", "/dev/vda1").ok(
            "findmnt -n -l -o TARGET,SOURCE",
            "/ airootfs\n/mnt /dev/vda2[/@]\n/mnt/boot /dev/vda1\n/mnt tmpfs\n",
        );
        let m = Machine {
            root: t.path().to_owned(),
            exec: script_with(s),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[6]
                && message.contains("/mnt is no longer /dev/vda2")
                && message.contains("mounted there: tmpfs")),
            "{r:?}"
        );
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("pacstrap")));
    }

    #[test]
    fn a_download_failure_stops_before_anything_is_installed() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script().fail(
                "bash /usr/local/share/simurvan/packaging/pacman-fetch.sh",
                "404",
            ),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(matches!(&r, Err(Error::Step { step, .. }) if *step == STEPS[5]));
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("pacstrap")));
    }

    #[test]
    fn a_disk_that_does_not_show_two_partitions_stops_before_formatting() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let s = same_vda(Script::default())
            .ok("bsdtar -xOf", "Server = https://a/$repo\n")
            .ok("lsblk -n -l -p -o PATH,TYPE /dev/vda", "/dev/vda disk\n")
            .lenient();
        let m = Machine {
            root: t.path().to_owned(),
            exec: s,
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(matches!(&r, Err(Error::Step { step, .. }) if *step == STEPS[2]));
        assert!(!m.exec.seen().iter().any(|c| c.starts_with("mkfs")));
    }

    /// Audit IL-09, ADR 0066: the erase reads the disk's partitions before
    /// anything is removed. Simurvan's entry on the disk's old EFI
    /// partition is removed at step 10; another Simurvan's on a partition
    /// no disk lists, and that was never on this disk (an SSD unplugged for
    /// the install), stays.
    #[test]
    fn an_erase_removes_its_disks_old_boot_entry_and_keeps_an_unplugged_disks() {
        const OLD_ESP: &str = "12345678-1234-1234-1234-123456789abc";
        const UNPLUGGED: &str = "87654321-4321-4321-4321-cba987654321";
        const LOADER: &str = "\\EFI\\simurvan\\BOOTX64.EFI";
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        crate::firmware::tests::entry(t.path(), 3, "Simurvan", OLD_ESP, LOADER);
        crate::firmware::tests::entry(t.path(), 4, "Simurvan", UNPLUGGED, LOADER);
        let exec = script()
            .ok(
                "lsblk -l -n -o PARTUUID /dev/vda",
                &format!("\n{OLD_ESP}\n"),
            )
            .ok("lsblk -n -l -o PARTUUID", &format!("{OWN_ESP}\n"));
        let (r, seen, _) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        assert!(
            in_order(pos("lsblk -l -n -o PARTUUID /dev/vda"), pos("wipefs")),
            "{seen:?}"
        );
        assert!(
            seen.iter()
                .any(|c| c == "efibootmgr --quiet --bootnum 0003 --delete-bootnum"),
            "{seen:?}"
        );
        assert!(
            !seen.iter().any(|c| c.contains("--bootnum 0004")),
            "{seen:?}"
        );
    }

    /// Audit IL-09, ADR 0066 decision 4: at step 10 the partitions on the
    /// machine cannot be listed, so the disk's old Simurvan entry is kept,
    /// as before; the install now says which entry, and why.
    #[test]
    fn an_old_boot_entry_kept_because_partitions_cannot_be_listed_is_said() {
        const OLD_ESP: &str = "12345678-1234-1234-1234-123456789abc";
        const LOADER: &str = "\\EFI\\simurvan\\BOOTX64.EFI";
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        crate::firmware::tests::entry(t.path(), 3, "Simurvan", OLD_ESP, LOADER);
        let exec = script_with(
            mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1")
                .ok(
                    "lsblk -l -n -o PARTUUID /dev/vda",
                    &format!("\n{OLD_ESP}\n"),
                )
                .fail(
                    "lsblk -n -l -o PARTUUID",
                    "lsblk: failed to access sysfs directory: /sys/dev/block",
                ),
        );
        let (r, seen, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            !seen.iter().any(|c| c.contains("--delete-bootnum")),
            "{seen:?}"
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("Boot0003")
                    && n.contains("could not be listed")
                    && n.contains("failed to access sysfs directory"))),
            "{events:?}"
        );
    }

    /// Audit IL-09: an old entry the firmware will not delete is kept, and
    /// the install says so with efibootmgr's words, never as if removed.
    #[test]
    fn an_old_boot_entry_the_firmware_will_not_remove_is_said() {
        const OLD_ESP: &str = "12345678-1234-1234-1234-123456789abc";
        const LOADER: &str = "\\EFI\\simurvan\\BOOTX64.EFI";
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        crate::firmware::tests::entry(t.path(), 3, "Simurvan", OLD_ESP, LOADER);
        let exec = script_with(
            mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1")
                .ok(
                    "lsblk -l -n -o PARTUUID /dev/vda",
                    &format!("\n{OLD_ESP}\n"),
                )
                .ok("lsblk -n -l -o PARTUUID", &format!("{OWN_ESP}\n"))
                .fail(
                    "efibootmgr --quiet --bootnum 0003 --delete-bootnum",
                    "Could not delete variable: Input/output error",
                ),
        );
        let (r, _, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            !events
                .iter()
                .any(|e| matches!(e, Event::Note(n) if n.starts_with("Removed") && n.contains("Boot0003"))),
            "{events:?}"
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("Boot0003") && n.contains("Input/output error"))),
            "{events:?}"
        );
    }

    /// Audit IL-09: an EFI partition GUID blkid could not read is no
    /// partition without one. The entry is refused as before (never
    /// guessed), and the note gives blkid's error, not "no partition GUID".
    #[test]
    fn an_efi_partition_guid_blkid_cannot_read_is_said_with_its_error() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script_with(
            mounted(Script::default(), 7, "/dev/vda2", "/dev/vda1").fail(
                "blkid -s PARTUUID -o value /dev/vda1",
                "blkid: error: /dev/vda1: No such device or address",
            ),
        );
        let (r, seen, events) = whole_install(t.path(), exec);
        assert!(r.is_ok(), "{r:?}");
        assert!(
            !seen.iter().any(|c| c.starts_with("efibootmgr --create")),
            "{seen:?}"
        );
        assert!(
            events.iter().any(|e| matches!(e, Event::Note(n)
                if n.contains("kept no boot entry")
                    && n.contains("could not be read")
                    && n.contains("No such device or address"))),
            "{events:?}"
        );
    }

    /// ADR 0066 decision 3: the disk's partitions that cannot be read stop
    /// step 1 before the disk is touched, never an empty list.
    #[test]
    fn partitions_that_cannot_be_read_before_the_erase_stop_it() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script().fail(
            "lsblk -l -n -o PARTUUID /dev/vda",
            "lsblk: /dev/vda: not a block device",
        );
        let (r, seen, _) = whole_install(t.path(), exec);
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[1] && message.contains("not a block device")),
            "{r:?}"
        );
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("wipefs") || c.starts_with("sgdisk")),
            "{seen:?}"
        );
    }

    /// The commands that change a disk: none may run on a disk that is not
    /// the one confirmed (audit IC-1).
    fn erased_or_written(seen: &[String]) -> Vec<String> {
        seen.iter()
            .filter(|c| {
                [
                    "wipefs",
                    "sgdisk",
                    "mkfs",
                    "cryptsetup",
                    "partprobe",
                    "vgchange",
                    "dmsetup",
                    "mdadm",
                ]
                .iter()
                .any(|p| c.starts_with(p))
            })
            .cloned()
            .collect()
    }

    /// Audit IC-1, ADR 0069 decision 4: the disk is read again right
    /// before step 1, and the same disk under its path is installed to.
    #[test]
    fn the_confirmed_disk_is_read_again_before_it_is_erased_and_the_same_disk_passes() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let (r, seen, events) = whole_install(t.path(), script());
        assert!(r.is_ok(), "{r:?}");
        let pos = |p: &str| seen.iter().position(|c| c.starts_with(p));
        let read = pos(&identity_call("/dev/vda"));
        assert!(in_order(read, pos("wipefs -a -f /dev/vda")), "{seen:?}");
        assert!(
            in_order(read, pos("lsblk -l -n -o PARTUUID /dev/vda")),
            "{seen:?}"
        );
        // Read before step 1 begins: a refusal is then "nothing changed".
        let step1 = events
            .iter()
            .position(|e| matches!(e, Event::Start(1, _)))
            .expect("step 1");
        let at = events
            .iter()
            .position(|e| matches!(e, Event::Detail(d) if d.contains("ID-LINK")));
        assert!(at.is_some_and(|a| a < step1), "{events:?}");
    }

    /// Audit IC-1: a USB disk unplugged after the summary and another one
    /// plugged in under the same name is never erased.
    #[test]
    fn another_disk_under_the_confirmed_path_is_refused_and_nothing_is_written() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        // The person's backup disk now answers at /dev/vda.
        let s = Script::default().respond(&identity_call("/dev/vda"), |_| {
            identity_json("/dev/vda", 64_023_257_088, "Backup Plus", Some("NA9X"))
        });
        let (r, seen, events) = whole_install(
            t.path(),
            script_with(mounted(s, 7, "/dev/vda2", "/dev/vda1")),
        );
        assert!(
            matches!(&r, Err(Error::Disk(why)) if why.contains("/dev/vda is now another disk")
                && why.contains("Backup Plus") && why.contains("serial NA9X")
                && why.contains("QEMU") && why.contains(NOT_THE_DISK)),
            "{r:?}"
        );
        assert_eq!(erased_or_written(&seen), Vec::<String>::new(), "{seen:?}");
        assert!(
            !events.iter().any(|e| matches!(e, Event::Start(1, _))),
            "{events:?}"
        );
        // The journal ends with the refusal, at step 1 not begun.
        let journal = std::fs::read_to_string(
            t.path()
                .join(crate::events::JOURNAL.trim_start_matches('/')),
        )
        .unwrap_or_default();
        assert!(journal.contains("now another disk"), "{journal}");
    }

    /// Audit IC-1: a disk that reports no serial number is compared by
    /// what it does report; a serial that appears or goes is another disk.
    #[test]
    fn a_missing_serial_is_compared_as_missing() {
        let run = |model: &'static str, serial: Option<&'static str>| {
            let t = tempfile::tempdir().expect("temp dir");
            setup(t.path());
            let s = Script::default().respond(&identity_call("/dev/vda"), move |_| {
                identity_json("/dev/vda", 42_949_672_960, model, serial)
            });
            whole_install(
                t.path(),
                script_with(mounted(s, 7, "/dev/vda2", "/dev/vda1")),
            )
        };
        // The fixture's disk has no serial: the same model and size pass.
        let (r, _, _) = run("QEMU", None);
        assert!(r.is_ok(), "{r:?}");
        // A serial where there was none: another disk.
        let (r, seen, _) = run("QEMU", Some("S2"));
        assert!(
            matches!(&r, Err(Error::Disk(w)) if w.contains("serial S2")),
            "{r:?}"
        );
        assert_eq!(erased_or_written(&seen), Vec::<String>::new());
        // No serial, another model: another disk.
        let (r, seen, _) = run("Generic Flash", None);
        assert!(
            matches!(&r, Err(Error::Disk(w)) if w.contains("Generic Flash")),
            "{r:?}"
        );
        assert_eq!(erased_or_written(&seen), Vec::<String>::new());
    }

    /// Audit IC-1: lsblk that cannot read the disk again (it is gone, or
    /// answers no disk at that path) stops the install before step 1.
    #[test]
    fn a_disk_that_cannot_be_read_again_is_refused() {
        for answer in [
            None,
            Some(r#"{"blockdevices":[]}"#),
            Some(
                r#"{"blockdevices":[{"path":"/dev/vda","type":"part","size":1,"model":null,"serial":null}]}"#,
            ),
        ] {
            let t = tempfile::tempdir().expect("temp dir");
            setup(t.path());
            let s = match answer {
                None => Script::default().fail(
                    &identity_call("/dev/vda"),
                    "lsblk: /dev/vda: not a block device",
                ),
                Some(a) => {
                    Script::default().respond(&identity_call("/dev/vda"), move |_| a.to_owned())
                }
            };
            // A failure is scripted, not a responder: script_with's own
            // answer must not be reached first.
            let s = if answer.is_none() {
                script_with_no_disk(mounted(s, 7, "/dev/vda2", "/dev/vda1"))
            } else {
                script_with(mounted(s, 7, "/dev/vda2", "/dev/vda1"))
            };
            let (r, seen, _) = whole_install(t.path(), s);
            assert!(
                matches!(&r, Err(Error::Disk(w)) if w.contains("/dev/vda")
                    && (w.contains("cannot be read again") || w.contains("no longer on this machine"))),
                "{answer:?}: {r:?}"
            );
            assert_eq!(erased_or_written(&seen), Vec::<String>::new(), "{answer:?}");
        }
    }

    /// Audit IC-1: *Run again* repeats the confirmed plan, possibly much
    /// later: the disk is read again then too, and a disk swapped in since
    /// the first run is not erased.
    #[test]
    fn run_again_reads_the_disk_again_and_refuses_a_swapped_one() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let swapped = std::rc::Rc::new(std::cell::Cell::new(false));
        let now = swapped.clone();
        let s = Script::default()
            .respond(&identity_call("/dev/vda"), move |_| {
                if now.get() {
                    identity_json("/dev/vda", 42_949_672_960, "QEMU", Some("OTHER"))
                } else {
                    identity_json("/dev/vda", 42_949_672_960, "QEMU", None)
                }
            })
            // Each run reads the snapshot's server list.
            .respond("bsdtar -xOf", |_| "Server = https://a/$repo\n".into())
            .fail("mkfs.fat", "mkfs.fat: unable to open /dev/vda1");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script_with(mounted(s, 7, "/dev/vda2", "/dev/vda1")),
            arch: simurvan_system::Arch::X86_64,
        };
        // Run 1 stops at step 4: the disk was erased.
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, .. }) if *step == STEPS[3]),
            "{r:?}"
        );
        let first = m.exec.seen().len();
        assert!(m.exec.seen().iter().any(|c| c == "wipefs -a -f /dev/vda"));
        // Another disk takes /dev/vda; R runs the same plan again.
        swapped.set(true);
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Disk(w)) if w.contains("serial OTHER")),
            "{r:?}"
        );
        let again: Vec<String> = m.exec.seen()[first..].to_vec();
        assert!(
            again
                .iter()
                .any(|c| c.starts_with(&identity_call("/dev/vda"))),
            "{again:?}"
        );
        assert_eq!(erased_or_written(&again), Vec::<String>::new(), "{again:?}");
    }

    /// Audit IC-1, ADR 0088: the block image is written as raw bytes onto
    /// the root partition at step 7. A disk swapped in after step 1 is
    /// read again there: nothing is written to it, not the image and not
    /// the fallback's file system.
    #[test]
    fn the_block_image_is_never_written_to_a_disk_swapped_in_after_step_1() {
        let (seen, _, dev, _) = block_install(Block::Swapped);
        assert!(dev.iter().all(|b| *b == 0xee), "the partition was written");
        let reads = seen
            .iter()
            .filter(|c| c.starts_with(&identity_call("/dev/vda")))
            .count();
        assert_eq!(reads, 2, "{seen:?}");
        for never in ["mkfs.btrfs", "btrfstune", "mount -t btrfs"] {
            assert!(
                !seen.iter().any(|c| c.starts_with(never)),
                "{never}: {seen:?}"
            );
        }
    }

    /// Audit IL-07: "nothing mounted" is only true when lsblk could say so.
    #[test]
    fn a_failing_lsblk_stops_the_erase_before_anything_is_written() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let exec = script().fail(
            "lsblk -n -l -p -o PATH,MOUNTPOINTS /dev/vda",
            "lsblk: /dev/vda: not a block device",
        );
        let (r, seen, _) = whole_install(t.path(), exec);
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[1] && message.contains("not a block device")),
            "{r:?}"
        );
        assert!(
            !seen
                .iter()
                .any(|c| c.starts_with("wipefs") || c.starts_with("sgdisk")),
            "{seen:?}"
        );
    }

    /// Audit IL-07: when findmnt fails, the stop says so, not that nothing
    /// is mounted.
    #[test]
    fn a_failing_findmnt_is_named_when_the_new_system_is_checked() {
        let m = Machine {
            root: PathBuf::from("/"),
            exec: Script::default().fail("findmnt", "findmnt: cannot open /proc/self/mountinfo"),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = target_mounted(&m, STEPS[7], "/mnt", "/dev/vda2", "/dev/vda1");
        assert!(
            r.as_ref().is_err_and(|e| {
                let e = e.to_string();
                e.contains("mountinfo") && !e.contains("mounted there: nothing")
            }),
            "{r:?}"
        );
    }

    /// Audit IL-12: a keymap table that cannot be read is said as such,
    /// not blamed on the keyboard chosen.
    #[test]
    fn an_unreadable_keymap_table_is_named_not_the_keyboard() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        std::fs::remove_file(t.path().join("usr/share/systemd/kbd-model-map"))
            .expect("remove the live table");
        let (r, seen, _) = whole_install(t.path(), script());
        assert!(
            matches!(&r, Err(Error::Preflight(why))
                if why.contains("kbd-model-map") && why.contains("No such file")
                    && !why.contains("no graphical layout")),
            "{r:?}"
        );
        assert!(!seen.iter().any(|c| c.starts_with("wipefs")));
    }

    #[test]
    fn leftovers_of_an_interrupted_run_are_released_and_a_held_disk_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let s = same_vda(Script::default())
            .ok("bsdtar -xOf", "Server = https://a/$repo\n")
            .fail("umount -R /mnt", "target is busy")
            .ok(
                "lsblk -n -l -p -o PATH,MOUNTPOINTS /dev/vda",
                "/dev/vda\n/dev/vda2 /srv/data\n",
            )
            .lenient();
        let m = Machine {
            root: t.path().to_owned(),
            exec: s,
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Step { step, message }) if *step == STEPS[1] && message.contains("/srv/data")),
            "{r:?}"
        );
        let seen = m.exec.seen();
        assert!(
            seen.iter()
                .any(|c| c.starts_with("pkill -f gpg-agent.*--homedir /mnt/etc/pacman.d/gnupg"))
        );
        assert!(
            seen.iter().any(|c| c == "umount -R -l /mnt"),
            "no lazy unmount after a busy one"
        );
        assert!(
            !seen.iter().any(|c| c.starts_with("wipefs")),
            "erased a disk that is in use"
        );
    }

    #[test]
    fn the_machine_layer_is_written_before_the_users_first_files() {
        let t = tempfile::tempdir().expect("temp dir");
        setup(t.path());
        let c = confirmed().expect("fixture plan");
        let m = Machine {
            root: t.path().to_owned(),
            exec: script(),
            arch: simurvan_system::Arch::X86_64,
        };
        let r = install(&m, &Env::default(), &c, &mut |_| {});
        assert!(r.is_ok(), "{r:?}");
        let seen = m.exec.seen();
        // ADR 0028: /etc/simurvan from this machine, then setup-user from
        // Simurvan's one home.
        let detect = seen
            .iter()
            .position(|c| c == "arch-chroot /mnt simurvan machine detect");
        let setup = seen
            .iter()
            .position(|c| c.ends_with("/usr/share/simurvan/bin/setup-user"));
        assert!(
            detect.is_some() && setup.is_some() && detect < setup,
            "{seen:?}"
        );
    }

    #[test]
    fn every_install_gets_the_default_apps_and_developer_tools_once() {
        let l = package_list(Arch::X86_64, "foot\ngit # twice\nfuzzel\n");
        // ADR 0233: the browser and the editor's companions are on the
        // medium for x86_64; languages, Docker and the rest are the
        // Install section's choices, never installed by default.
        for p in ["rust", "go", "docker", "jdk-openjdk", "libreoffice-fresh"] {
            assert!(!l.iter().any(|x| x == p), "{p} in {l:?}");
        }
        for p in [
            "chromium",
            "lazygit",
            "lua-language-server",
            "nautilus",
            "neovim",
            "base-devel",
            "uv",
            "podman",
            "foot",
            "fuzzel",
        ] {
            assert!(l.iter().any(|x| x == p), "{p} missing from {l:?}");
        }
        assert_eq!(l.iter().filter(|x| *x == "git").count(), 1);
        // GPU compute is never installed by default.
        assert!(
            !l.iter()
                .any(|x| x.starts_with("cuda") || x.starts_with("rocm"))
        );
    }
}
