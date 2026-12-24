//! `simurvan-installer`: install Simurvan from the live ISO (ADR 0022).
//!
//! ```text
//! simurvan-installer                 the guided install (terminal interface)
//! simurvan-installer --no-reboot     the same, back to the shell when done
//! simurvan-installer --answers FILE  unattended, from KEY=VALUE lines
//! simurvan-installer --plan FILE     show what the answers would do, change nothing
//! simurvan-installer --medium-check  check the boot medium (the simurvan-medium-check service)
//! simurvan-installer --medium-manifest DIR         print the manifest of DIR (iso/build.sh)
//! simurvan-installer --table-packages ARCH         the hardware table's packages (iso/driver-cache.sh)
//! simurvan-installer --medium-verify DIR KEYRING   check DIR as a medium (iso/build.sh)
//! simurvan-installer --driver-cache                this medium's driver cache, checked (ISO E2E)
//! simurvan-installer --root-image-layout           the block image's subvolumes (iso/root-image.sh)
//! simurvan-installer --root-image-mkfs STAGE OUT PROFILE  its mkfs.btrfs call (iso/root-image.sh)
//! simurvan-installer --block-image-write IMAGE SHA256 DEVICE  step 7's copy alone (tests/adr_0088_test.sh)
//! simurvan-installer --block-image-after DEVICE MOUNT UUID    the commands that follow it, one per line
//! ```
//!
//! Nothing here writes to stdout with `print!` or `println!`: they panic
//! (exit 101) when the reader went away (`--table-packages … | head`, a
//! build script's pipe that closed), and stop the install or check half
//! way (audit RC-17). A command's product goes through [`emit`], a line of
//! its report through [`say!`].
#![deny(clippy::print_stdout)]

/// A line of the installer's report on stdout (an unattended install's
/// steps, a check's verdict), as `println!` takes it, through [`say`]:
/// never a panic, never a stop.
macro_rules! say {
    ($($arg:tt)*) => {
        $crate::say(&format!("{}\n", format_args!($($arg)*)))
    };
}

mod tui;

use simurvan_install_core::answers::Answers;
use simurvan_install_core::image::OnMedium;
use simurvan_install_core::medium::{self, Verdict};
use simurvan_install_core::plan::Plan;
use simurvan_install_core::steps::{self, Env, Event};
use simurvan_install_core::{disks, hardware, instance, preflight};
use simurvan_system::Machine;
use std::fmt::Write as _;
use std::io::Write as _;
use std::path::Path;
use std::process::ExitCode;

fn main() -> ExitCode {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let r = match args
        .iter()
        .map(String::as_str)
        .collect::<Vec<_>>()
        .as_slice()
    {
        [] => tui::run(true),
        ["--no-reboot"] => tui::run(false),
        ["--answers", f] => unattended(f, true),
        ["--plan", f] => unattended(f, false),
        ["--render", dir] => tui::render_all(std::path::Path::new(dir)),
        ["--medium-check"] => medium_check(),
        // simurvan-medium-check.service's last step, however the check
        // ended (audit RX-IN-2): one that ended before its verdict leaves
        // "unavailable", never "checking".
        ["--medium-stopped"] => medium::stopped(
            &Machine::system(),
            &std::env::var("SERVICE_RESULT").unwrap_or_else(|_| "stopped".to_owned()),
        ),
        // Build time (iso/make-image.sh): exit 0 when NAME may be chosen as
        // a user name (the image's own users and groups must not be).
        ["--check-username", name] => simurvan_install_core::answers::check_username(name),
        // Build time (iso/build.sh, ADR 0027): what the image installs, and
        // the files it leaves to the live root.
        ["--packages", base] => std::fs::read_to_string(base)
            .map_err(|e| format!("{base}: {e}"))
            .and_then(|t| emit(&lines(steps::package_list(simurvan_system::Arch::HOST, &t)))),
        ["--image-shared", target, live, out] => image_shared(target, live, out),
        // Build time (iso/root-image.sh, ADR 0087): the subvolumes the
        // block image is laid out in, and the mkfs.btrfs call that writes
        // a staged tree to it the same way every time.
        ["--root-image-layout"] => emit(&simurvan_install_core::root_image::layout()),
        ["--root-image-mkfs", stage, out, profile] => root_image_mkfs(stage, out, profile),
        // Step 7's block image (ADR 0088), alone, for its test on a loop
        // device: planned, checked against SHA256, written as the install
        // writes it; then the commands the install runs after the copy.
        ["--block-image-write", image, sha, device] => block_image_write(image, sha, device),
        ["--block-image-after", device, mnt, uuid] => block_image_after(device, mnt, uuid),
        // Build time (iso/driver-cache.sh, ADR 0045): every package of
        // Arch's repositories the hardware table can give on ARCH.
        ["--table-packages", arch] => simurvan_install_core::hardware_plan::Table::embedded()
            .map_err(|e| e.to_string())
            .and_then(|t| emit(&lines(t.arch_packages(arch)))),
        // Exit status 0 when this medium carries the system image (the
        // install then needs no network; iso simurvan-install).
        // 0 the image is here, 1 this ISO was built without it, 2 the
        // medium was not found again (simurvan-install stops on 2: an
        // offline ISO never falls back to downloading).
        ["--has-image"] => match simurvan_install_core::image::on_medium(&Machine::system()) {
            OnMedium::Image => Ok(()),
            OnMedium::NoImage => return ExitCode::from(1),
            OnMedium::NotFound(why) => {
                warn(&format!("the install medium was not found again: {why}"));
                return ExitCode::from(2);
            }
        },
        // The ISO E2E (iso-live.sh, release step R1): the medium's driver
        // cache, read as the install reads it (the manifest's signature,
        // the index as built) and held to the table (ADR 0045).
        ["--driver-cache"] => driver_cache(),
        ["--medium-manifest", dir] => medium::write_manifest(simurvan_system::Arch::HOST, Path::new(dir)).and_then(|t| emit(&t)),
        ["--medium-verify", dir, keyring] => medium_verify(dir, keyring),
        // The ISO E2E (medium-x86_64.sh, ADR 0310): the disks as the
        // guided install offers them, one line each: the disk the ISO runs
        // from, then every disk with "offered" or "refused: <why>".
        ["--disks"] => disks_offered(),
        ["-h" | "--help"] => emit(
            "simurvan-installer [--no-reboot | --answers FILE | --plan FILE | --render DIR | --medium-check]\n",
        ),
        _ => Err(
            "usage: simurvan-installer [--no-reboot | --answers FILE | --plan FILE | --render DIR | --medium-check]"
                .to_owned(),
        ),
    };
    match r {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            warn(&format!("error: {e}"));
            ExitCode::FAILURE
        }
    }
}

/// `--disks`: what the disk screen would offer, as text a test reads.
fn disks_offered() -> Result<(), String> {
    let m = Machine::system();
    let boot = disks::boot_disk(&m);
    let found = disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())?;
    let report = hardware::gather(&m, &tui::report_disks(&found, boot.as_deref()))?;
    emit(&disks_text(boot.as_deref(), &found, &report))
}

/// Each disk's verdict by the rule the *Disk* screen reads
/// ([`tui::refusal`]): the disk's own refusal, then the hardware report's
/// stop on it (Greptile on #367: a failing disk was said "offered").
fn disks_text(boot: Option<&str>, found: &[disks::Disk], report: &hardware::Report) -> String {
    let mut out = format!("boot {}\n", boot.unwrap_or("unknown"));
    for d in found {
        match tui::refusal(d, report) {
            None => {
                let _ = writeln!(out, "disk {} offered", d.path);
            }
            Some(why) => {
                let _ = writeln!(out, "disk {} refused: {}", d.path, why.words());
            }
        }
    }
    out
}

/// Writes what a command gives (a list a build script reads, a manifest,
/// a rendered call) to stdout. A reader that went away is no error: the
/// command finishes and exits as it would have.
///
/// # Errors
///
/// Any other failed write (a full disk behind a redirect), in words: the
/// product is incomplete, so the command fails.
fn emit(text: &str) -> Result<(), String> {
    write_stdout(text).map_err(|e| format!("could not write the output: {e}"))
}

/// Writes a line of the installer's report on what it did or is doing to
/// stdout; [`say!`] takes it as `println!` does. The work decides the exit,
/// never the line: a reader that went away is not said, any other write
/// failure is said once on stderr, and the work goes on either way.
pub(crate) fn say(text: &str) {
    static WARNED: std::sync::atomic::AtomicBool = std::sync::atomic::AtomicBool::new(false);
    if let Err(e) = write_stdout(text)
        && !WARNED.swap(true, std::sync::atomic::Ordering::Relaxed)
    {
        warn(&format!("warning: could not write the output: {e}"));
    }
}

/// A line on stderr for the person. One that cannot be written (stderr
/// closed, its reader gone) is dropped, never a panic as `eprintln!` makes
/// it: the exit status still says how the work ended (audit RX-IN-12).
pub(crate) fn warn(text: &str) {
    let _ = writeln!(std::io::stderr().lock(), "{text}");
}

/// `text` on stdout, flushed; a reader that went away (EPIPE: Rust ignores
/// SIGPIPE) is no error.
fn write_stdout(text: &str) -> std::io::Result<()> {
    let mut out = std::io::stdout().lock();
    match out.write_all(text.as_bytes()).and_then(|()| out.flush()) {
        Err(e) if e.kind() == std::io::ErrorKind::BrokenPipe => Ok(()),
        r => r,
    }
}

/// Each item on its own line, for [`emit`].
fn lines<T: std::fmt::Display>(items: impl IntoIterator<Item = T>) -> String {
    let mut text = String::new();
    for item in items {
        // Writing to a String cannot fail.
        let _ = writeln!(text, "{item}");
    }
    text
}

/// `--root-image-mkfs STAGE OUT PROFILE`: the mkfs.btrfs call for the
/// staged tree, one `env`/`arg` line each (ADR 0087).
fn root_image_mkfs(stage: &str, out: &str, profile: &str) -> Result<(), String> {
    use simurvan_install_core::root_image;
    let level = root_image::level(profile)
        .ok_or_else(|| format!("the compression profile is release or fast, not {profile:?}"))?;
    let m = root_image::mkfs(Path::new(stage), out, level)?;
    emit(&m.render()?)
}

/// 64 hex digits as the 32 bytes of a SHA-256.
fn sha256_hex(s: &str) -> Result<[u8; 32], String> {
    let bad = || format!("not a SHA-256 (64 hex digits): {s:?}");
    if s.len() != 64 {
        return Err(bad());
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        *o = u8::from_str_radix(s.get(2 * i..2 * i + 2).ok_or_else(bad)?, 16).map_err(|_| bad())?;
    }
    Ok(out)
}

/// `--block-image-write IMAGE SHA256 DEVICE`: step 7's copy of the block
/// image (ADR 0088), planned, written and checked exactly as the install
/// does (ADR 0097), nothing after it.
fn block_image_write(image: &str, sha: &str, device: &str) -> Result<(), String> {
    use simurvan_install_core::block_image as bi;
    let (image, device) = (Path::new(image), Path::new(device));
    let size = std::fs::metadata(image)
        .map_err(|e| format!("{}: {e}", image.display()))?
        .len();
    let sb = bi::Super::read(image)?;
    let plan = bi::plan(
        image,
        size,
        &sb,
        Some(sha256_hex(sha)?),
        bi::device_size(device)?,
    )
    .map_err(|r| r.to_string())?;
    let began = std::time::Instant::now();
    bi::write(&plan, device, &mut |_, _| {})?;
    say!(
        "wrote {} bytes of {} to {} ({} bytes) in {:.2} s; file system UUID {}",
        plan.size,
        image.display(),
        device.display(),
        plan.device_size,
        began.elapsed().as_secs_f64(),
        bi::uuid_text(&plan.image_fsid)
    );
    Ok(())
}

/// `--block-image-after DEVICE MOUNT UUID`: what follows the copy, one
/// line each: `before PROGRAM ARGS...` (before the subvolumes are
/// mounted), then `after PROGRAM ARGS...`.
fn block_image_after(device: &str, mnt: &str, uuid: &str) -> Result<(), String> {
    use simurvan_install_core::block_image as bi;
    let hex: String = uuid.chars().filter(|c| *c != '-').collect();
    if uuid.len() != 36 || hex.len() != 32 {
        return Err(format!("not a UUID: {uuid:?}"));
    }
    let mut new = [0u8; 16];
    for (i, b) in new.iter_mut().enumerate() {
        *b = hex
            .get(2 * i..2 * i + 2)
            .and_then(|h| u8::from_str_radix(h, 16).ok())
            .ok_or_else(|| format!("not a UUID: {uuid:?}"))?;
    }
    let a = bi::after_write(device, mnt, &new);
    let mut text = String::new();
    for (when, list) in [("before", &a.before_mount), ("after", &a.after_mount)] {
        for c in list {
            // Writing to a String cannot fail.
            let _ = writeln!(text, "{when} {} {}", c.program, c.args.join(" "));
        }
    }
    emit(&text)
}

/// `--driver-cache`: the cache on the medium the live system booted from,
/// opened as the install opens it, then held to the embedded table.
fn driver_cache() -> Result<(), String> {
    use simurvan_install_core::driver_cache;
    let m = Machine::system();
    let cache = driver_cache::open_at(&m, &m.path(medium::BOOTMNT))?
        .ok_or_else(|| format!("this medium has no {}", driver_cache::DIR))?;
    let table = simurvan_install_core::hardware_plan::Table::embedded()
        .map_err(|e| e.to_string())?
        .arch_packages(std::env::consts::ARCH);
    emit(&format!(
        "{}\n",
        cache.index.audit(&table, &driver_cache::leave_out())?
    ))
}

#[allow(
    clippy::many_single_char_names,
    reason = "m for the machine, a for the answers, as in the core"
)]
fn unattended(file: &str, install: bool) -> Result<(), String> {
    let m = Machine::system();
    // One set of paths for every step, from the first release to the last
    // (audit RC-18).
    let env = Env::default();
    if install && let Some(why) = preflight::refuse(&m, &preflight::checks(&m)) {
        return Err(why);
    }
    let text = std::fs::read_to_string(file).map_err(|e| format!("{file}: {e}"))?;
    if install {
        wait_for_medium(&m)?;
    }
    let a = Answers::parse(&text).map_err(|e| format!("{file}: {e}"))?;
    // Checked against this live system before anything else (audit IC-5):
    // a user name its packages took stops here, not after the erase.
    a.check_live(Path::new("/"))
        .map_err(|e| format!("{file}: {e}"))?;
    // Held until the process ends (audit RX-IN-1): a second installer is
    // refused before it touches this one's install. A plan only reads.
    let _installer = install
        .then(|| instance::claim(&m, &env, &instance::this_process()))
        .transpose()?;
    let boot = disks::boot_disk(&m);
    let found = disks::discover(&m, boot.as_deref()).map_err(|e| e.to_string())?;
    let erase = a.erase.clone();
    let plan = Plan::new(&found, a).map_err(|e| e.to_string())?;
    // ADR 0025 decision 3: the same report as the guided install, kept for
    // the new system; a stop line stops here too (steps::install).
    let report = hardware::gather(&m, &tui::report_disks(&found, boot.as_deref()))?;
    say!("==> Simurvan installer, unattended from {file}");
    say!("    {}:", plan.disk_heading());
    for l in plan.erased() {
        say!("      {l}");
    }
    say!("    Then:");
    for l in plan.actions() {
        say!("      {l}");
    }
    for w in plan.warnings() {
        say!("    ! {w}");
    }
    say!("    This computer (ADR 0025):");
    for i in &report.items {
        let todo = if i.todo.is_empty() {
            String::new()
        } else {
            format!(" ({})", i.todo)
        };
        say!("      {:<4} {}: {}{todo}", i.level.word(), i.what, i.found);
    }
    // ADR 0042 H2a: what the install adds for this hardware, and why.
    say!("    What the install adds for this hardware (ADR 0042):");
    for l in steps::hardware_preview(&m, &env) {
        say!("      {l}");
    }
    if !install {
        return Ok(());
    }
    // ADR 0033: an encrypted disk this keyboard cannot unlock is refused
    // before anything is written.
    if let Some(i) = report.against_encryption().filter(|_| plan.answers.encrypt) {
        return Err(format!("{file}: ENCRYPT: {}. {}", i.found, i.todo));
    }
    // ERASE repeats the disk: the typed confirmation of the guided install
    // (for a free-space install too: the disk is written to).
    let c = plan
        .confirm(&erase, Path::new("/"))
        .map_err(|e| format!("{file}: ERASE: {e}"))?;
    if let Some(p) =
        simurvan_install_core::hardware::power(std::path::Path::new("/")).filter(|p| p.too_low())
    {
        return Err(format!(
            "the battery is at {}%: plug in the charger and run this again",
            p.percent.unwrap_or(0)
        ));
    }
    let began = run_steps(&m, &env, &c)?;
    finish(&m, &env)?;
    say!(" ok the install's steps took {}", tenths(began.elapsed()));
    if let Some(line) = recovery_key_line(
        Path::new(steps::RECOVERY_KEY),
        std::io::IsTerminal::is_terminal(&std::io::stdout()),
    ) {
        say!("{line}");
    }
    say!(" ok Simurvan is installed. Remove the USB stick (in the VM: eject the ISO) and reboot.");
    Ok(())
}

/// The unattended install's line about the recovery key in `key_file`
/// (encrypted installs only; `None` without one). The key itself only when
/// stdout is a terminal (`on_terminal`), where a person reads it; else
/// (a serial console's capture, a CI or ssh log, a pipe) the line names
/// the file, root's alone (made new with mode 0600, never through a link,
/// in `/run/simurvan` on the live system's RAM; `secret::write_secret`), so
/// the secret is never in a log (audit RC-22, ADR 0143, audit RX-IN-8).
fn recovery_key_line(key_file: &Path, on_terminal: bool) -> Option<String> {
    let key = std::fs::read_to_string(key_file).ok()?;
    Some(if on_terminal {
        format!(
            " ok Recovery key (write it down; it opens the disk if the passphrase is forgotten): {}",
            key.trim()
        )
    } else {
        format!(
            " ok Recovery key: not printed, as this output is not a terminal. It is in {} (root only, in memory): copy it somewhere safe before you reboot; it opens the disk if the passphrase is forgotten.",
            key_file.display()
        )
    })
}

/// The install's steps with their ok lines and full log; a failure lets go
/// of the disk first (`after_failure`). Returns when the steps began.
fn run_steps(
    m: &Machine<simurvan_system::System>,
    env: &Env,
    c: &simurvan_install_core::plan::Confirmed,
) -> Result<std::time::Instant, String> {
    let n = steps::STEPS.len();
    forget_released(m);
    // The same full log as the guided install (every command and file,
    // INSTALL_LOG), and each step's seconds on its ok line (ADR 0039).
    let mut log = tui::InstallLog::new(Path::new(tui::INSTALL_LOG));
    log.begin();
    let began = std::time::Instant::now();
    let mut step_began = began;
    let r = steps::install(m, env, c, &mut |e| {
        log.event(&e);
        match e {
            Event::Start(i, name) => {
                step_began = std::time::Instant::now();
                say!("==> [{}/{n}] {name}", i + 1);
            }
            Event::Done(i) => say!(
                " ok [{}/{n}] {} ({})",
                i + 1,
                steps::STEPS[i],
                tenths(step_began.elapsed())
            ),
            Event::Note(s) => say!("    {s}"),
            // The guided install's details view; tens of thousands of lines here.
            Event::Detail(_) | Event::Progress(..) => {}
        }
    })
    .map_err(|e| e.to_string());
    log.end(&r);
    if let Err(e) = r {
        return Err(after_failure(m, env, e));
    }
    Ok(began)
}

/// An unattended install that stopped: let go of what it held, as the
/// guided install's R does (the new system's mount, the encrypted root, its
/// keyring and unpacking jobs), so the shell it returns to has its disk
/// free; then say what was let go of, and what is still held.
fn after_failure<E: simurvan_system::Exec>(m: &Machine<E>, env: &Env, error: String) -> String {
    let mapper = m.path(&format!("/dev/mapper/{}", steps::MAPPER));
    let was_open = mapper.exists();
    steps::release_previous(m, env);
    let mounted = std::fs::read_to_string(m.path("/proc/self/mountinfo")).map(|t| {
        let mounts = simurvan_system::layout::parse_mountinfo(&t);
        simurvan_system::layout::mounted_at(&mounts, &env.mnt).is_some()
    });
    let mut said = error;
    // Writing to a String cannot fail.
    let _ = match mounted {
        Ok(false) => write!(said, "\n{} is unmounted", env.mnt),
        Ok(true) => write!(
            said,
            "\n{} is still mounted: umount -R {} before running this again",
            env.mnt, env.mnt
        ),
        Err(e) => write!(
            said,
            "\ncould not read the mounts ({e}): check {} with findmnt",
            env.mnt
        ),
    };
    if was_open {
        if mapper.exists() {
            let _ = write!(
                said,
                "; the encrypted root is still open: cryptsetup close {}",
                steps::MAPPER
            );
        } else {
            said.push_str("; the encrypted root is closed");
        }
    }
    said
}

/// Seconds with one decimal, as the ok lines say them: `12.3 s`.
fn tenths(d: std::time::Duration) -> String {
    format!("{:.1} s", d.as_secs_f64())
}

/// `--image-shared TARGET LIVE OUT`: the files of the built system TARGET
/// that the live root LIVE holds byte for byte, as `OUT/shared.list` (with
/// each file's time in TARGET, which the install gives its copy) and
/// `OUT/shared.exclude` (tar's `-X` list).
fn image_shared(target: &str, live: &str, out: &str) -> Result<(), String> {
    use simurvan_install_core::image;
    let list = image::dedup(Path::new(target), Path::new(live))?;
    let text = image::Shared::render_list(&list);
    let o = Path::new(out);
    std::fs::write(o.join(image::SHARED), text).map_err(|e| format!("{out}: {e}"))?;
    std::fs::write(o.join("shared.exclude"), image::excludes(&list))
        .map_err(|e| format!("{out}: {e}"))?;
    let bytes: u64 = list.iter().map(|s| s.size).sum();
    say!(
        "{} files, {} MiB, shared with the live root",
        list.len(),
        bytes >> 20
    );
    Ok(())
}

/// The `simurvan-medium-check` service (ADR 0025): check the medium,
/// keeping the verdict in [`medium::STATE`] as it goes. Fails (the unit
/// shows red) when the medium is not good.
fn medium_check() -> Result<(), String> {
    let m = Machine::system();
    medium::publish(&m, &Verdict::Checking { done: 0, total: 0 })?;
    let mut publish_err = None;
    let v = medium::check(&m, &mut |p| {
        if let Err(e) = medium::publish(&m, p) {
            publish_err.get_or_insert(e);
        }
    });
    medium::publish(&m, &v)?;
    if let Some(e) = publish_err {
        return Err(e);
    }
    say!("{}", v.summary());
    if v.allows_install() {
        Ok(())
    } else {
        Err(v.summary())
    }
}

/// `iso/build.sh`, after the ISO is written: its tree, read back, checked
/// as the live system will check it.
fn medium_verify(dir: &str, keyring: &str) -> Result<(), String> {
    let m = Machine::system();
    let v = medium::check_at(&m, Path::new(dir), Path::new(keyring), &mut |_| {});
    match v {
        Verdict::Good { .. } => {
            say!("{}", v.summary());
            Ok(())
        }
        _ => Err(v.summary()),
    }
}

/// An unattended install waits for the medium's verdict and begins only on
/// a good one (ADR 0025).
fn wait_for_medium(m: &Machine<simurvan_system::System>) -> Result<(), String> {
    // Ends: a check that does not start, or stops, is unavailable (audit
    // RX-IN-2).
    let mut watch = medium::Watch::new(std::time::Instant::now());
    let mut shown = None;
    loop {
        let v = watch.verdict(m, std::time::Instant::now());
        if v.is_final() {
            say!("==> {}", v.summary());
            return if v.allows_install() {
                Ok(())
            } else {
                Err(v.summary())
            };
        }
        if let Verdict::Checking { done, total } = v {
            let tenth = (total > 0).then(|| done.saturating_mul(10) / total);
            if tenth != shown {
                shown = tenth;
                say!("==> {}", v.summary());
            }
        }
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
}

/// Where [`finish`] says the new system's disk was let go of.
const RELEASED: &str = "/run/simurvan/released";

/// An earlier install's word on letting go of its disk, gone before a new
/// install starts.
pub(crate) fn forget_released<E: simurvan_system::Exec>(m: &Machine<E>) {
    let _ = std::fs::remove_file(m.path(RELEASED));
}

/// Unmount the new system at `env.mnt`, after a last sync.
pub(crate) fn finish<E: simurvan_system::Exec>(m: &Machine<E>, env: &Env) -> Result<(), String> {
    let r = release_new_system(m, env);
    // For whatever waits on the install (a test VM, a script): written
    // once the disk is let go of, with how that went.
    let said = match &r {
        Ok(()) => "ok\n".to_owned(),
        Err(e) => format!("error: {e}\n"),
    };
    let _ = std::fs::create_dir_all(m.path("/run/simurvan"));
    let _ = std::fs::write(m.path(RELEASED), said);
    r
}

/// Sync, unmount everything under `env.mnt` and close the encrypted root,
/// the same mount point and mapper node (under the machine's root) that
/// the install and [`after_failure`] use (audit RC-18).
fn release_new_system<E: simurvan_system::Exec>(m: &Machine<E>, env: &Env) -> Result<(), String> {
    m.exec.output("sync", &[]).map_err(|e| e.to_string())?;
    m.exec
        .output("umount", &["-R", &env.mnt])
        .map_err(|e| e.to_string())?;
    // The encrypted root (ADR 0024) is closed, so the reboot finds it clean.
    if m.path(&format!("/dev/mapper/{}", steps::MAPPER)).exists() {
        m.exec
            .output("cryptsetup", &["close", steps::MAPPER])
            .map_err(|e| e.to_string())?;
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use std::cell::RefCell;

    /// ADR 0310: `--disks` says the boot disk, then each disk offered or
    /// refused with its reason, one line each, as the ISO E2E reads it.
    #[test]
    fn disks_text_names_the_boot_disk_and_each_verdict() {
        let json = r#"{"blockdevices":[
          {"path":"/dev/sdb","type":"disk","size":16106127360,"model":"Stick","serial":"S","tran":"usb","rm":true,"ro":false,"fstype":null,"label":null,"mountpoints":[null]},
          {"path":"/dev/vda","type":"disk","size":21474836480,"model":null,"serial":null,"tran":null,"rm":false,"ro":false,"fstype":null,"label":null,"mountpoints":[null]}
        ]}"#;
        let found = disks::parse(json, Some("/dev/sdb")).expect("parsed");
        let none = hardware::Report::parse("ok\tfirmware\tUEFI\n");
        let t = disks_text(Some("/dev/sdb"), &found, &none);
        assert_eq!(
            t,
            "boot /dev/sdb\ndisk /dev/sdb refused: the Simurvan ISO runs from this disk\ndisk /dev/vda offered\n"
        );
        assert!(disks_text(None, &[], &none).starts_with("boot unknown\n"));
        // Greptile on #367: a disk the hardware report stops (its own
        // health) is refused on the Disk screen, so `--disks` says so too,
        // in the same words.
        let failing = hardware::Report::parse(
            "ok\tfirmware\tUEFI\nstop\tdisk /dev/vda\tthe disk reports that it is failing\tinstall to another disk\n",
        );
        assert_eq!(
            disks_text(Some("/dev/sdb"), &found, &failing),
            "boot /dev/sdb\ndisk /dev/sdb refused: the Simurvan ISO runs from this disk\ndisk /dev/vda refused: the disk reports that it is failing; install to another disk\n"
        );
    }

    /// Records each command; `cryptsetup close` removes the mapper node and
    /// `umount -R` the mount line, as the real programs would.
    #[derive(Debug)]
    struct Rec {
        root: std::path::PathBuf,
        seen: RefCell<Vec<String>>,
    }

    impl simurvan_system::Exec for Rec {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            let cmd = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            if cmd == format!("cryptsetup close {}", steps::MAPPER) {
                let _ = std::fs::remove_file(self.root.join("dev/mapper").join(steps::MAPPER));
            }
            if cmd == "umount -R /mnt" {
                let _ = std::fs::write(self.root.join("proc/self/mountinfo"), "");
            }
            self.seen.borrow_mut().push(cmd);
            Ok(String::new())
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
            self.output(program, args).map(|_| 0)
        }
    }

    #[test]
    fn a_failed_unattended_install_lets_go_of_the_disk_and_says_so() {
        let t = tempfile::tempdir().expect("temp dir");
        let root = t.path();
        std::fs::create_dir_all(root.join("dev/mapper")).expect("mkdir");
        std::fs::write(root.join("dev/mapper").join(steps::MAPPER), "").expect("node");
        std::fs::create_dir_all(root.join("proc/self")).expect("mkdir");
        std::fs::write(
            root.join("proc/self/mountinfo"),
            "90 1 0:40 / /mnt rw - btrfs /dev/mapper/simurvan rw\n",
        )
        .expect("mountinfo");
        let m = Machine {
            root: root.to_owned(),
            exec: Rec {
                root: root.to_owned(),
                seen: RefCell::new(Vec::new()),
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let said = after_failure(&m, &Env::default(), "step 6 failed".into());
        let seen = m.exec.seen.borrow();
        assert!(seen.iter().any(|c| c == "umount -R /mnt"), "{seen:?}");
        assert!(
            seen.iter()
                .any(|c| *c == format!("cryptsetup close {}", steps::MAPPER)),
            "{seen:?}"
        );
        assert!(said.starts_with("step 6 failed"), "{said}");
        assert!(said.contains("/mnt is unmounted"), "{said}");
        assert!(said.contains("closed"), "{said}");
    }

    /// Audit RC-18: letting go of a finished install used `/mnt` and the
    /// live system's `/dev/mapper`, whatever `Env.mnt` and the machine's
    /// root were. It now unmounts `env.mnt` and closes the mapper node
    /// under the machine's root, as `after_failure` does.
    #[test]
    fn a_finished_install_lets_go_of_its_own_mount_and_mapper() {
        let t = tempfile::tempdir().expect("temp dir");
        let root = t.path();
        std::fs::create_dir_all(root.join("dev/mapper")).expect("mkdir");
        std::fs::write(root.join("dev/mapper").join(steps::MAPPER), "").expect("node");
        let m = Machine {
            root: root.to_owned(),
            exec: Rec {
                root: root.to_owned(),
                seen: RefCell::new(Vec::new()),
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let env = Env {
            mnt: "/target".into(),
            ..Env::default()
        };
        assert_eq!(finish(&m, &env), Ok(()));
        let seen = m.exec.seen.borrow();
        assert_eq!(
            *seen,
            [
                "sync".to_owned(),
                "umount -R /target".to_owned(),
                format!("cryptsetup close {}", steps::MAPPER),
            ]
        );
        assert_eq!(
            std::fs::read_to_string(root.join("run/simurvan/released"))
                .ok()
                .as_deref(),
            Some("ok\n")
        );
    }

    const KEY: &str = "123456-234567-345678-456789-567890-678901-789012-890123";

    #[test]
    fn the_recovery_key_is_printed_only_to_a_terminal() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = t.path().join("recovery-key");
        std::fs::write(&file, format!("{KEY}\n")).expect("write");
        let shown = recovery_key_line(&file, true).expect("a line");
        assert!(shown.ends_with(&format!(": {KEY}")), "{shown}");
        let logged = recovery_key_line(&file, false).expect("a line");
        assert!(
            !logged.contains("123456"),
            "the key reached a log: {logged}"
        );
        assert!(logged.contains(&file.display().to_string()), "{logged}");
        assert!(logged.contains("not printed"), "{logged}");
    }

    #[test]
    fn an_install_without_a_recovery_key_says_nothing_of_one() {
        let t = tempfile::tempdir().expect("temp dir");
        let file = t.path().join("recovery-key");
        assert_eq!(recovery_key_line(&file, true), None);
        assert_eq!(recovery_key_line(&file, false), None);
    }
}
