//! The machine layer (ADR 0028): `simurvan machine detect` writes what it
//! finds about this machine's screens and GPU into `/etc/simurvan`, and
//! `simurvan monitors apply` scales a screen plugged in while the desktop
//! runs. Both scale a screen the same way, from its real size: see
//! [`scale_for`].

use crate::{EXIT_FAILED, EXIT_IO};
use serde::Deserialize;
use simurvan_install_core::nvidia;
use simurvan_system::display;
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

/// The first line of every file `machine detect` writes. A file in
/// `/etc/simurvan` without it is the admin's and is never replaced.
pub const MARKER: &str = "-- Written by `simurvan machine detect`";
const MARKER_TXT: &str = "# Written by `simurvan machine detect`";
/// The same, as the first line of a JSON file (a `//` key is a comment to
/// the shell's layers, ADR 0028).
const MARKER_JSON: &str = "{\"//\": \"Written by `simurvan machine detect`";

/// Scales Hyprland can show without blur, as steps of 1/120 (the
/// fractional-scale protocol's unit): 1, 1.25, 4/3, 1.5, 1.6, 5/3, 1.75, 2,
/// 2.25, 2.4, 2.5, 8/3, 3.
pub(crate) const STEPS: [u32; 13] = [
    120, 150, 160, 180, 192, 200, 210, 240, 270, 288, 300, 320, 360,
];

/// Pixels per inch a screen is drawn for at scale 1: a laptop panel is
/// seen from closer than a desktop monitor, so it takes more.
const TARGET_INTERNAL: f64 = 135.0;
const TARGET_EXTERNAL: f64 = 110.0;

/// A laptop's own panel (seen from closer).
pub fn is_internal(output: &str) -> bool {
    ["eDP", "LVDS", "DSI"].iter().any(|p| output.starts_with(p))
}

/// Pixels per inch along the diagonal, or `None` when the reported size
/// cannot be the screen's: no size, smaller than 9 inches (a projector or
/// TV that reports its aspect ratio, 16x9 cm), or a shape that differs
/// from the picture's by more than a fifth.
pub fn dpi(px: (u32, u32), mm: (u32, u32)) -> Option<f64> {
    let (pw, ph) = (f64::from(px.0), f64::from(px.1));
    let (mw, mh) = (f64::from(mm.0), f64::from(mm.1));
    if px.0 == 0 || px.1 == 0 || mw.hypot(mh) < 230.0 {
        return None;
    }
    let shape = (pw / ph) / (mw / mh);
    if !(0.8..=1.25).contains(&shape) {
        return None;
    }
    Some(pw.hypot(ph) / (mw.hypot(mh) / 25.4))
}

/// A scale is valid for a mode when the picture stays whole pixels.
pub(crate) fn valid(px: (u32, u32), step: u32) -> bool {
    (u64::from(px.0) * 120).is_multiple_of(u64::from(step))
        && (u64::from(px.1) * 120).is_multiple_of(u64::from(step))
}

/// The scale for a screen, in 1/120 steps, or `None` when its size is
/// unknown (Hyprland's own guess then stays). Never below 1: the nearest
/// valid step to `dpi / target`; on a tie, the smaller one.
pub fn scale_for(output: &str, px: (u32, u32), mm: (u32, u32)) -> Option<u32> {
    let d = dpi(px, mm)?;
    let target = if is_internal(output) {
        TARGET_INTERNAL
    } else {
        TARGET_EXTERNAL
    };
    let want = (d / target).max(1.0);
    let mut best = 120;
    let mut best_diff = f64::MAX;
    for &s in &STEPS {
        if !valid(px, s) {
            continue;
        }
        let diff = (f64::from(s) / 120.0 - want).abs();
        if diff < best_diff - 1e-9 {
            best = s;
            best_diff = diff;
        }
    }
    Some(best)
}

/// A step as Hyprland reads it: `1`, `1.25`, `1.333333`.
pub fn show(step: u32) -> String {
    if step.is_multiple_of(120) {
        return (step / 120).to_string();
    }
    let mut s = format!("{:.6}", f64::from(step) / 120.0);
    while s.ends_with('0') {
        s.pop();
    }
    s
}

/// The screen size an EDID gives, in millimetres: the base block's
/// centimetres (as the kernel reports it to Hyprland), else the first
/// detailed timing's millimetres.
pub fn edid_mm(edid: &[u8]) -> Option<(u32, u32)> {
    if edid.len() < 128 || edid[..8] != [0, 255, 255, 255, 255, 255, 255, 0] {
        return None;
    }
    let (w, h) = (u32::from(edid[21]) * 10, u32::from(edid[22]) * 10);
    if w > 0 && h > 0 {
        return Some((w, h));
    }
    let d = &edid[54..72];
    if d[0] == 0 && d[1] == 0 {
        return None;
    }
    let w = u32::from(d[12]) | (u32::from(d[14] >> 4) << 8);
    let h = u32::from(d[13]) | (u32::from(d[14] & 0x0f) << 8);
    (w > 0 && h > 0).then_some((w, h))
}

/// The screen's size as exactly as its EDID gives it, in millimetres
/// (ADR 0321), for what a person reads (its diagonal, its pixel density).
/// The base block says centimetres (bytes 21 and 22); the first detailed
/// timing says millimetres (bytes 66 to 68). The timing is the finer
/// one, taken when it agrees with the base block to within that block's
/// own centimetre (10 mm each way); when they disagree, the base block
/// wins, as the kernel takes it (a timing's size is the one vendors leave
/// wrong, a 16 x 9 aspect ratio in it among them). [`edid_mm`] stays the
/// kernel's reading for everything that decides (the scale).
pub fn edid_size(edid: &[u8]) -> Option<(u32, u32)> {
    if edid.len() < 128 || edid[..8] != [0, 255, 255, 255, 255, 255, 255, 0] {
        return None;
    }
    let base = (u32::from(edid[21]) * 10, u32::from(edid[22]) * 10);
    let d = &edid[54..72];
    let timing = (d[0] != 0 || d[1] != 0)
        .then(|| {
            (
                u32::from(d[12]) | (u32::from(d[14] >> 4) << 8),
                u32::from(d[13]) | (u32::from(d[14] & 0x0f) << 8),
            )
        })
        .filter(|&(w, h)| w > 0 && h > 0);
    match (base, timing) {
        ((0, _) | (_, 0), t) => t,
        (b, Some(t)) if b.0.abs_diff(t.0) <= 10 && b.1.abs_diff(t.1) <= 10 => Some(t),
        (b, _) => Some(b),
    }
}

/// One connected screen as sysfs shows it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Screen {
    pub output: String,
    pub px: (u32, u32),
    pub mm: Option<(u32, u32)>,
    /// [`edid_size`]: the finer size, for what a person reads.
    pub size: Option<(u32, u32)>,
}

fn parse_mode(line: &str) -> Option<(u32, u32)> {
    let (w, h) = line.trim().split_once('x')?;
    let h: String = h.chars().take_while(char::is_ascii_digit).collect();
    Some((w.parse().ok()?, h.parse().ok()?))
}

pub(crate) fn entries(dir: &Path) -> Vec<String> {
    let mut v: Vec<String> = std::fs::read_dir(dir)
        .map(|r| {
            r.filter_map(Result::ok)
                .map(|e| e.file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    v.sort();
    v
}

/// Connected screens under `sys/class/drm`: `card1-eDP-1` is output
/// `eDP-1`, its first mode is the preferred one.
pub fn screens(sys: &Path) -> Vec<Screen> {
    let drm = sys.join("class/drm");
    let mut out = Vec::new();
    for name in entries(&drm) {
        let Some((card, output)) = name.split_once('-') else {
            continue;
        };
        if !card.starts_with("card") {
            continue;
        }
        let d = drm.join(&name);
        let status = std::fs::read_to_string(d.join("status")).unwrap_or_default();
        if status.trim() != "connected" {
            continue;
        }
        let modes = std::fs::read_to_string(d.join("modes")).unwrap_or_default();
        let Some(px) = modes.lines().next().and_then(parse_mode) else {
            continue;
        };
        let edid = std::fs::read(d.join("edid")).ok();
        let mm = edid.as_deref().and_then(edid_mm);
        let size = edid.as_deref().and_then(edid_size);
        out.push(Screen {
            output: output.to_owned(),
            px,
            mm,
            size,
        });
    }
    out
}

/// One GPU: its card, kernel driver and PCI vendor.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gpu {
    pub card: String,
    pub driver: String,
    pub vendor: String,
    /// Mesa has no 3D driver for this card, so Hyprland and its clients
    /// draw with llvmpipe on the CPU ([`draws_in_software`]).
    pub software: bool,
}

/// Kernel display drivers (as `device/driver` names them) that Mesa has no
/// 3D driver for: KMS only. On these Mesa's GBM and EGL fall back to
/// `kms_swrast` (llvmpipe on the card's primary node) by themselves, so
/// Hyprland and every client draw in software with nothing set (ADR 0050).
/// The firmware's framebuffer (`simple-framebuffer`, simpledrm) is one: a
/// GPU no driver took, or `nomodeset`.
pub const NO_3D: [&str; 11] = [
    "ast",
    "bochs-drm",
    "cirrus",
    "cirrus-qemu",
    "gud",
    "hyperv_drm",
    "mgag200",
    "qxl",
    "simple-framebuffer",
    "udl",
    "vboxvideo",
];

/// Whether the card draws in software: a driver of [`NO_3D`], or a virtio
/// GPU without virgl. A virtio GPU's card hangs off its PCI function
/// (driver `virtio-pci`) with the virtio device below it, or is the virtio
/// device itself (virtio-mmio); bit 0 of its `features`
/// (`VIRTIO_GPU_F_VIRGL`, one character per bit) says whether it has 3D.
/// Any other driver is taken to have its 3D driver: that is never claimed
/// wrongly as software, only checked by Hyprland itself.
pub fn draws_in_software(dev: &Path, driver: &str) -> bool {
    if NO_3D.contains(&driver) {
        return true;
    }
    if driver != "virtio-pci" && driver != "virtio_gpu" {
        return false;
    }
    let virgl = |d: &Path| {
        std::fs::read_to_string(d.join("features")).is_ok_and(|f| f.trim_start().starts_with('1'))
    };
    if virgl(dev) {
        return false;
    }
    !entries(dev)
        .iter()
        .filter(|n| n.starts_with("virtio"))
        .any(|n| virgl(&dev.join(n)))
}

/// GPUs under `sys/class/drm` (`card0`, `card1`, …).
pub fn gpus(sys: &Path) -> Vec<Gpu> {
    let drm = sys.join("class/drm");
    let mut out = Vec::new();
    for name in entries(&drm) {
        if !name.starts_with("card") || name.contains('-') {
            continue;
        }
        let dev = drm.join(&name).join("device");
        let driver = std::fs::read_link(dev.join("driver"))
            .ok()
            .and_then(|p| p.file_name().map(|f| f.to_string_lossy().into_owned()))
            .unwrap_or_default();
        let vendor = std::fs::read_to_string(dev.join("vendor"))
            .unwrap_or_default()
            .trim()
            .to_owned();
        out.push(Gpu {
            card: name,
            software: draws_in_software(&dev, &driver),
            driver,
            vendor,
        });
    }
    out
}

/// `VMware`'s virtual GPU: Hyprland cannot show what GPU clients draw there
/// (Hyprland #16175, aquamarine #360), so its clients draw in software
/// ([`CLIENT_SOFTWARE`]) and Hyprland draws the cursor (ADR 0036).
/// Simurvan's Hyprland carries a fix (ADR 0038) that is not yet proven on
/// `VMware`, so this stays until it is.
pub fn needs_software(gpus: &[Gpu]) -> bool {
    gpus.iter().any(|g| g.driver == "vmwgfx")
}

/// The environment that makes Hyprland's clients draw in software: Mesa's
/// GL (and so Qt's and GTK's EGL), Qt Quick and GTK 4. For clients only,
/// never for Hyprland itself: Hyprland given `LIBGL_ALWAYS_SOFTWARE` has no
/// renderer left (aquamarine #360). The same set is in
/// /usr/share/simurvan/bin/client-env, for a start forced into software
/// rendering by the login screen's watchdog (ADR 0036).
pub const CLIENT_SOFTWARE: [(&str, &str); 3] = [
    ("LIBGL_ALWAYS_SOFTWARE", "1"),
    ("QT_QUICK_BACKEND", "software"),
    ("GSK_RENDERER", "cairo"),
];

/// `/etc/simurvan/client.env`: the environment Hyprland's clients get on
/// this machine (the login screen, the shell, the apps the keys open, and
/// through systemd and D-Bus the apps they start), never Hyprland itself.
/// `KEY=value` lines; read by /usr/share/simurvan/bin/client-env.
pub fn client_env(gpus: &[Gpu]) -> String {
    let mut s = format!(
        "{MARKER_TXT} at install and at every boot (ADR 0036).\n\
         # Machine layer: environment for Hyprland's clients, never for Hyprland\n\
         # itself. Remove the first line to keep this file as yours.\n"
    );
    if needs_software(gpus) {
        s.push_str(
            "# VMware's GPU (vmwgfx): Hyprland cannot show what GPU clients draw\n\
             # (Hyprland #16175, aquamarine #360); they draw in software.\n\
             # Simurvan's Hyprland carries a fix not yet proven on VMware (ADR 0038):\n\
             # to try GPU drawing, remove the first line and the lines below.\n",
        );
        for (k, v) in CLIENT_SOFTWARE {
            let _ = writeln!(s, "{k}={v}");
        }
    } else {
        s.push_str("# Nothing needed.\n");
    }
    s
}

/// `/etc/simurvan/monitors.lua`: one rule per screen whose size is known.
pub fn monitors_lua(screens: &[Screen]) -> String {
    let mut s = format!(
        "{MARKER} at install and at every boot (ADR 0028).\n\
         -- Machine layer: each screen connected then, at its preferred mode, with\n\
         -- the scale its real size asks for. Remove the first line to keep\n\
         -- this file as yours; your own changes are better in\n\
         -- ~/.config/simurvan/monitors.lua.\n"
    );
    for sc in screens {
        match sc
            .mm
            .and_then(|mm| scale_for(&sc.output, sc.px, mm).map(|st| (mm, st)))
        {
            Some((mm, step)) => {
                let _ = writeln!(
                    s,
                    "-- {}: {}x{} px, {}x{} mm\nhl.monitor({{ output = \"{}\", mode = \"preferred\", position = \"auto\", scale = {} }})",
                    sc.output,
                    sc.px.0,
                    sc.px.1,
                    mm.0,
                    mm.1,
                    sc.output,
                    show(step)
                );
            }
            None => {
                let _ = writeln!(
                    s,
                    "-- {}: {}x{} px, size unknown: Hyprland's own scale",
                    sc.output, sc.px.0, sc.px.1
                );
            }
        }
    }
    s
}

/// `/etc/simurvan/env.lua`: GPU fallbacks for Hyprland itself. What its
/// clients need is in [`client_env`]: a line here would reach Hyprland too.
pub fn env_lua(gpus: &[Gpu]) -> String {
    let mut s = format!(
        "{MARKER} at install and at every boot (ADR 0028).\n\
         -- Machine layer: environment this machine's GPU needs. Remove the first\n\
         -- line to keep this file as yours.\n"
    );
    if needs_software(gpus) {
        s.push_str(
            "-- VMware's GPU (vmwgfx): Hyprland draws the cursor. Its clients draw\n\
             -- in software through /etc/simurvan/client.env (ADR 0036).\n\
             hl.config({ cursor = { no_hardware_cursors = true } })\n",
        );
    } else {
        s.push_str("-- Nothing needed.\n");
    }
    s
}

/// GPU compute the machine could run (CUDA, ROCm): never installed by
/// default (ADR 0028), named so the owner knows what to add.
pub fn compute(gpus: &[Gpu]) -> Vec<&'static str> {
    let mut v = Vec::new();
    if gpus.iter().any(|g| g.vendor == "0x10de") {
        v.push("nvidia: CUDA is not installed (Arch's cuda; it runs on NVIDIA's driver, never on nouveau)");
    }
    if gpus
        .iter()
        .any(|g| g.vendor == "0x1002" && g.driver == "amdgpu")
    {
        v.push("amd: ROCm is not installed (sudo pacman -S rocm-hip-runtime)");
    }
    v
}

/// `/etc/simurvan/machine.txt`: what was found, for people and doctor.
pub fn machine_txt(screens: &[Screen], gpus: &[Gpu], nvidia: &[nvidia::Found]) -> String {
    let mut s = format!("{MARKER_TXT} at install and at every boot (ADR 0028).\n");
    for g in gpus {
        let _ = writeln!(s, "gpu\t{}\t{}\t{}", g.card, g.driver, g.vendor);
    }
    // How the desktop draws on each card (ADR 0050): Mesa decides it by the
    // driver; this says ahead what it will be, for people and doctor, and
    // the ISO E2E holds it to Mesa's own renderer on every QEMU display.
    for g in gpus {
        if g.software {
            let what = if NO_3D.contains(&g.driver.as_str()) {
                "has no 3D driver"
            } else {
                "has no 3D (virtio_gpu without virgl)"
            };
            let _ = writeln!(
                s,
                "render\t{}\tsoftware\t{} {what}: Mesa draws with llvmpipe (the CPU)",
                g.card, g.driver
            );
        } else {
            let _ = writeln!(s, "render\t{}\tgpu\t{}", g.card, g.driver);
        }
    }
    for sc in screens {
        let size = sc
            .mm
            .map_or_else(|| "?".into(), |m| format!("{}x{}mm", m.0, m.1));
        let scale = sc
            .mm
            .and_then(|mm| scale_for(&sc.output, sc.px, mm))
            .map_or_else(|| "auto".into(), show);
        let _ = writeln!(
            s,
            "screen\t{}\t{}x{}\t{size}\tscale {scale}",
            sc.output, sc.px.0, sc.px.1
        );
    }
    // Each NVIDIA GPU, with or without a DRM card: the driver class the
    // hardware table gives its device id, and what is bound now (ADR 0053).
    for n in nvidia {
        let _ = writeln!(s, "{}", n.line());
    }
    if needs_software(gpus) {
        s.push_str("quirk\tvmwgfx: clients draw in software (client.env), no hardware cursor\n");
    }
    for c in compute(gpus) {
        let _ = writeln!(s, "compute\t{c}");
    }
    s
}

/// `/etc/simurvan/bar.json`, the machine layer of the shell's bar (ADR
/// 0028): the island's date as the machine's time zone asks (ADR 0138).
/// The Persian (Solar Hijri) date only where the zone is exactly
/// `Asia/Tehran` (`regions::PERSIAN_ZONE`, the rule ADR 0078 keeps for the
/// keyboard), the Gregorian one, in English, everywhere else and when the
/// zone cannot be read. `zone` is [`time_zone`]'s.
pub fn bar_json(zone: Option<&str>) -> String {
    let (date, why) = if zone == Some(simurvan_install_core::regions::PERSIAN_ZONE) {
        ("jalali", "the time zone is Asia/Tehran")
    } else {
        ("gregorian", "the time zone is not Asia/Tehran")
    };
    format!(
        "{MARKER_JSON} at every boot from the time zone (ADR 0138): {why}. Change these first words to keep the file as yours; ~/.config/simurvan/bar.json wins over it.\",\n \"date\": \"{date}\"}}\n"
    )
}

/// The machine's time zone, as systemd keeps it: the name after
/// `zoneinfo/` in the target of the `/etc/localtime` link under `root`
/// (localtime(5)). `None` with no link, or one into no zoneinfo tree.
pub fn time_zone(root: &Path) -> Option<String> {
    let target = std::fs::read_link(root.join("etc/localtime")).ok()?;
    let target = target.to_str()?;
    let (_, zone) = target.rsplit_once("zoneinfo/")?;
    (!zone.is_empty()).then(|| zone.to_owned())
}

/// Write `path` unless it exists without our marker (the admin's file).
/// Returns whether it was written.
///
/// An empty or blank file is ours: what a power cut can leave of a file
/// written just before it, never an admin's choice (one who wants none of
/// it removes the marker line, not every line). The write is atomic and
/// synced ([`crate::write_atomic`]): it runs at every boot, and a file it
/// left empty was otherwise kept as the admin's from then on.
fn write_ours(path: &Path, text: &str) -> std::io::Result<bool> {
    if let Ok(old) = std::fs::read_to_string(path) {
        let ours = old.trim().is_empty()
            || old.starts_with(MARKER)
            || old.starts_with(MARKER_TXT)
            || old.starts_with(MARKER_JSON);
        if !ours {
            return Ok(false);
        }
        if old == text {
            return Ok(true);
        }
    }
    crate::write_atomic(path, text.as_bytes(), false)?;
    Ok(true)
}

/// `simurvan machine gpu-modules`: the modules of this machine's GPU
/// drivers, one per line (ADR 0035 and its amendment of 2026-12-03: the
/// PCI display controllers' drivers, the virtio devices' under them,
/// and the DRM cards'; ADR 0121: also those their modaliases name, so a
/// boot that bound none still names them). Nothing printed is not an
/// error: a machine whose display has no driver module boots its fallback
/// on the firmware's framebuffer.
pub fn gpu_modules(root: &Path) -> ExitCode {
    let mut out = String::new();
    for m in simurvan_system::gpu::display_modules(root) {
        out.push_str(&m);
        out.push('\n');
    }
    // A reader that stops early is not an error; any other failed write is
    // exit 3 (audit RX-CL-6).
    crate::emit(&out).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

/// `simurvan machine detect`: write the machine layer's generated files.
pub fn detect(root: &Path) -> ExitCode {
    let sys = root.join("sys");
    let etc = root.join("etc/simurvan");
    let (sc, gp) = (screens(&sys), gpus(&sys));
    let nv = nvidia::found(root, std::env::consts::ARCH);
    let files: [(&str, String); 5] = [
        ("monitors.lua", monitors_lua(&sc)),
        ("env.lua", env_lua(&gp)),
        ("client.env", client_env(&gp)),
        ("machine.txt", machine_txt(&sc, &gp, &nv)),
        ("bar.json", bar_json(time_zone(root).as_deref())),
    ];
    for (name, text) in files {
        let p = etc.join(name);
        match write_ours(&p, &text) {
            Ok(true) => {}
            Ok(false) => say!("{}: kept (the admin's file)", p.display()),
            Err(e) => {
                eprintln!("error: {}: {e}", p.display());
                return ExitCode::from(EXIT_IO);
            }
        }
    }
    // The files are the work; this is their report.
    crate::say(&machine_txt(&sc, &gp, &nv));
    ExitCode::SUCCESS
}

/// The PCI display controllers (class `0x03xxxx`), each as
/// "DRIVER VENDOR:DEVICE" ("no driver" when none is bound): what a display
/// fallback names when no DRM card is left to name (ADR 0052).
pub fn pci_displays(sys: &Path) -> Vec<String> {
    let dir = sys.join("bus/pci/devices");
    let mut out = Vec::new();
    for name in entries(&dir) {
        let dev = dir.join(&name);
        let read = |f: &str| {
            std::fs::read_to_string(dev.join(f))
                .unwrap_or_default()
                .trim()
                .to_owned()
        };
        if !read("class").starts_with("0x03") {
            continue;
        }
        let driver = std::fs::read_link(dev.join("driver"))
            .ok()
            .and_then(|p| p.file_name().map(|f| f.to_string_lossy().into_owned()))
            .unwrap_or_else(|| "no driver".into());
        out.push(format!("{driver} {}:{}", read("vendor"), read("device")));
    }
    out
}

/// Whether anything can show a picture: a DRM card or an fbdev
/// framebuffer (`/sys/class/graphics/fb0`, `fb1`, …; never `fbcon`, the
/// console's own device, which is always there).
pub fn has_display(sys: &Path) -> bool {
    !gpus(sys).is_empty()
        || entries(&sys.join("class/graphics")).iter().any(|n| {
            n.strip_prefix("fb")
                .is_some_and(|r| r.starts_with(|c: char| c.is_ascii_digit()))
        })
}

/// Why the display fallback is not for this machine now, if it is not
/// (ADR 0052). `running` is the kernel's command line. Only a failure the
/// fallback can mend: on the firmware's framebuffer already there is
/// nothing left to keep off; with a picture there is no display missing;
/// with no display controller at all, keeping a driver off gives nothing.
pub fn display_refusal(sys: &Path, cause: display::Cause, running: &str) -> Option<String> {
    if display::has_param(running) {
        return Some(format!(
            "this boot is on the firmware's framebuffer already ({}): there is no driver left to keep off",
            display::PARAM
        ));
    }
    match cause {
        display::Cause::NoDisplay => {
            if has_display(sys) {
                return Some(
                    "a display is there (a DRM card or a framebuffer): nothing to mend".into(),
                );
            }
            if pci_displays(sys).is_empty() {
                return Some(
                    "no display controller on the PCI bus: keeping a driver off gives no picture"
                        .into(),
                );
            }
        }
        display::Cause::GlesBelow3 => {
            let g = gpus(sys);
            if g.is_empty() {
                return Some("no DRM card: no GPU driver to keep off".into());
            }
            if g.iter().all(|c| c.driver == "simple-framebuffer") {
                return Some("every card is the firmware's framebuffer already".into());
            }
        }
    }
    None
}

fn now_secs() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs())
}

/// `simurvan machine display-fallback --cause CAUSE` (ADR 0052): run by
/// /usr/share/simurvan/bin/login-fallback after the login screen failed at
/// this boot for a display cause. Records the fallback and applies it with
/// `simurvan update --state-only` (its snapshot pair and undo): every
/// Limine entry gets `nomodeset`, so from the next boot the firmware's
/// framebuffer shows the login screen, drawn by the CPU.
pub fn display_fallback(root: &Path, cause: &str) -> ExitCode {
    let Some(cause) = display::Cause::parse(cause) else {
        eprintln!("error: the cause is no-display or gles-below-3, not '{cause}'");
        return ExitCode::from(crate::EXIT_USAGE);
    };
    let m = simurvan_system::Machine {
        root: root.to_owned(),
        exec: simurvan_system::System,
        arch: simurvan_system::Arch::HOST,
    };
    if !m.is_root() {
        return crate::sys_cmds::fail(&simurvan_system::Error::NotRoot);
    }
    let sys = root.join("sys");
    let running = std::fs::read_to_string(root.join("proc/cmdline")).unwrap_or_default();
    if let Some(why) = display_refusal(&sys, cause, &running) {
        say!("display fallback: not for this boot: {why}");
        return ExitCode::from(EXIT_FAILED);
    }
    if !simurvan_system::limine::configured(&m) {
        say!(
            "display fallback: not booted by Limine; add {} to the kernel's command line yourself",
            display::PARAM
        );
        return ExitCode::from(EXIT_FAILED);
    }
    let mut gpu: Vec<String> = gpus(&sys)
        .iter()
        .map(|g| format!("{} {}", g.driver, g.vendor))
        .collect();
    if gpu.is_empty() {
        gpu = pci_displays(&sys);
    }
    let rec = display::Record {
        want: display::Want::Fallback,
        cause,
        gpu: if gpu.is_empty() {
            "unknown".into()
        } else {
            gpu.join(", ")
        },
        since: now_secs(),
        added: display::read(&m).is_some_and(|r| r.added),
    };
    if let Err(e) = display::write(&m, &rec) {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_IO);
    }
    apply_fallback(
        cause.says(),
        &rec.gpu,
        || crate::sys_cmds::update(false, true, None, Vec::new(), true),
        &mut std::io::stdout(),
    )
}

/// After the display fallback is recorded: apply it to the boot entries
/// with `apply` (`simurvan update --state-only`), and say it is in place
/// only once it is. A failed update leaves the record, so the next update
/// puts `nomodeset` on the entries.
fn apply_fallback(
    says: &str,
    gpu: &str,
    apply: impl FnOnce() -> ExitCode,
    out: &mut impl std::io::Write,
) -> ExitCode {
    // The journal and the person read these lines; a reader that went away
    // changes nothing about the fallback.
    let _ = writeln!(
        out,
        "display fallback: {says} (GPU: {gpu}); recorded, applying it to the boot entries"
    );
    let code = apply();
    // Skipped facts (ADR 0131) are not the display's: it is critical, so
    // an update that was kept made it true; the rest waits for its retry.
    if crate::sys_cmds::kept(code) {
        let _ = writeln!(
            out,
            "display fallback: from the next boot the GPU's driver is kept off the display ({}) and the firmware's framebuffer shows the login, drawn by the CPU",
            display::PARAM
        );
        return ExitCode::SUCCESS;
    }
    let _ = writeln!(
        out,
        "display fallback: recorded, but not on the boot entries yet: the update above failed; the next successful `simurvan update` adds {}",
        display::PARAM
    );
    code
}

/// `simurvan machine display-retry`: the GPU's driver again from the next
/// boot. `nomodeset` comes out of the entries (only when Simurvan put it
/// there) through `simurvan update --state-only`, and the record goes.
/// Should the login screen fail again, the fallback comes back by itself.
pub fn display_retry() -> ExitCode {
    let m = simurvan_system::Machine::system();
    if !m.is_root() {
        return crate::sys_cmds::fail(&simurvan_system::Error::NotRoot);
    }
    let Some(mut rec) = display::read(&m) else {
        say!("No display fallback is recorded: the GPU's driver is in use.");
        return ExitCode::SUCCESS;
    };
    if !rec.added {
        if let Err(e) = display::remove(&m) {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_IO);
        }
        say!(
            "{} was on the boot entries before Simurvan's fallback: it is yours and is kept (/boot/limine.conf).",
            display::PARAM
        );
        return ExitCode::SUCCESS;
    }
    rec.want = display::Want::Driver;
    if let Err(e) = display::write(&m, &rec) {
        eprintln!("error: {e}");
        return ExitCode::from(EXIT_IO);
    }
    let code = crate::sys_cmds::update(false, true, None, Vec::new(), true);
    if crate::sys_cmds::kept(code) {
        if let Err(e) = display::remove(&m) {
            eprintln!("error: {e}");
            return ExitCode::from(EXIT_IO);
        }
        say!(
            "The GPU's driver is tried again from the next boot ({} taken out). Should the login screen fail again, the fallback comes back by itself.",
            display::PARAM
        );
    }
    code
}

/// A screen as `hyprctl -j monitors` lists it.
#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HyprMonitor {
    pub name: String,
    /// Make, model and serial, as a `desc:` rule matches them.
    #[serde(default)]
    pub description: String,
    pub width: u32,
    pub height: u32,
    /// The mode's refresh rate in Hz; 0 when hyprctl gives none.
    #[serde(default)]
    pub refresh_rate: f64,
    /// Where the screen is in the layout, in logical pixels.
    #[serde(default)]
    pub x: i32,
    #[serde(default)]
    pub y: i32,
    #[serde(default)]
    pub physical_width: u32,
    #[serde(default)]
    pub physical_height: u32,
    pub scale: f64,
    /// The screen's rotation and flip as Wayland numbers it (0 normal,
    /// 1 90°, 2 180°, 3 270°, 4–7 the same flipped); the mode's `width`
    /// and `height` are before it.
    #[serde(default)]
    pub transform: u8,
    #[serde(default)]
    pub disabled: bool,
    /// Every mode the screen offers, as hyprctl writes them
    /// (`1920x1080@60.00Hz`); the Monitors panel lists them (ADR 0189).
    #[serde(default)]
    pub available_modes: Vec<String>,
    #[serde(default)]
    pub make: String,
    #[serde(default)]
    pub model: String,
    /// Hyprland's own number for the screen; `mirror_of` names it.
    #[serde(default)]
    pub id: i64,
    /// The id of the screen this one shows a copy of, or `none`
    /// (ADR 0254).
    #[serde(default)]
    pub mirror_of: String,
    /// Variable refresh is on now (ADR 0254).
    #[serde(default)]
    pub vrr: bool,
    /// Has the keyboard's focus.
    #[serde(default)]
    pub focused: bool,
    #[serde(default)]
    pub hardware_details: HyprHardware,
    #[serde(default)]
    pub active_workspace: HyprWorkspace,
}

/// What hyprctl says the screen's hardware can do.
#[derive(Debug, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HyprHardware {
    /// The screen and its link take a variable refresh rate.
    #[serde(default)]
    pub vrr_capable: bool,
}

/// The workspace a screen shows.
#[derive(Debug, Default, Deserialize)]
pub struct HyprWorkspace {
    #[serde(default)]
    pub id: i64,
}

impl HyprMonitor {
    /// The mode's sides as the screen shows them: a quarter turn (an odd
    /// `transform`) swaps them (audit RX-CL-9).
    fn shown(&self) -> (u32, u32) {
        if self.transform % 2 == 1 {
            (self.height, self.width)
        } else {
            (self.width, self.height)
        }
    }
}

/// Whether one of the user's own `hl.monitor` outputs (as the monitors
/// section passes them with `--skip`) names this screen: its connector
/// (`eDP-1`), `desc:` and the start of its description (Hyprland matches a
/// description from its start), or `""`, Hyprland's rule for every screen.
/// Such a screen is the user's: `monitors apply` never changes it (audit
/// UI-2).
pub fn ruled_by_user(m: &HyprMonitor, user: &[String]) -> bool {
    user.iter().any(|o| {
        o.is_empty()
            || *o == m.name
            || o.strip_prefix("desc:")
                .is_some_and(|d| !d.is_empty() && m.description.starts_with(d))
    })
}

/// The screens whose scale should change: (screen, step). A screen the
/// user has a rule for (`user`, see [`ruled_by_user`]) is left alone; one
/// that reports no size gets its size from the EDID under `sys`, else is
/// left alone; one already at its scale is left alone.
pub fn plan<'a>(
    monitors: &'a [HyprMonitor],
    sys: &Path,
    user: &[String],
) -> Vec<(&'a HyprMonitor, u32)> {
    let known = screens(sys);
    let mut out = Vec::new();
    for m in monitors
        .iter()
        .filter(|m| !m.disabled && !ruled_by_user(m, user))
    {
        let mm = if m.physical_width > 0 && m.physical_height > 0 {
            Some((m.physical_width, m.physical_height))
        } else {
            known.iter().find(|s| s.output == m.name).and_then(|s| s.mm)
        };
        let Some(step) = mm.and_then(|mm| scale_for(&m.name, (m.width, m.height), mm)) else {
            continue;
        };
        if (f64::from(step) / 120.0 - m.scale).abs() > 0.01 {
            out.push((m, step));
        }
    }
    out
}

/// One screen's new rule: its scale (in 1/120 steps), its refresh rate in
/// Hz and its place in the layout, in logical pixels.
#[derive(Debug)]
pub struct Change<'a> {
    pub monitor: &'a HyprMonitor,
    pub step: u32,
    pub refresh: f64,
    pub x: i32,
    pub y: i32,
}

/// The fastest refresh rate the screen offers at the resolution it shows
/// now, when it is faster than the rate it runs at (ADR 0275). Hyprland
/// starts a screen at the mode its EDID prefers, which on many fast
/// laptop panels and monitors is 60 Hz though 120, 144 or 165 Hz is
/// offered at the same resolution. The resolution itself is never
/// changed: the preferred one is the screen's native one, and a "highest
/// resolution" can be a 4096-wide mode at 24 Hz on a television. A rate
/// less than half a hertz faster is the same rate written another way.
/// One pass over the modes, no allocation.
pub fn faster_rate(m: &HyprMonitor) -> Option<f64> {
    let mut best = m.refresh_rate;
    for mode in &m.available_modes {
        let Some((size, rate)) = mode.split_once('@') else {
            continue;
        };
        let Some((w, h)) = size.split_once('x') else {
            continue;
        };
        if w.parse::<u32>().ok() != Some(m.width) || h.parse::<u32>().ok() != Some(m.height) {
            continue;
        }
        if let Ok(hz) = rate.trim_end_matches("Hz").parse::<f64>()
            && hz.is_finite()
            && hz > best
        {
            best = hz;
        }
    }
    (best > m.refresh_rate + 0.5).then_some(best)
}

/// A screen's size in logical pixels at scale `scale` (Hyprland divides
/// the mode by the scale).
fn logical(px: u32, scale: f64) -> i32 {
    #[allow(
        clippy::cast_possible_truncation,
        reason = "a mode's side over a scale of at least 0.25 fits an i32"
    )]
    let v = (f64::from(px) / scale).round() as i32;
    v
}

/// The rules [`plan`]'s scales need, with the layout kept together (audit
/// RC-21): a screen that touched another's right (or bottom) edge before
/// still touches it after that screen's logical size changed, so a scale
/// change leaves no gap and no overlap. Screens are placed in order of
/// their old `x` (then `y`), so a row or a column of three follows along.
/// A screen whose scale stays but whose place moves gets a rule too; a
/// screen the user rules (`user`) or that is disabled is never moved.
pub fn arrange<'a>(
    monitors: &'a [HyprMonitor],
    planned: &[(&'a HyprMonitor, u32)],
    user: &[String],
) -> Vec<Change<'a>> {
    let on: Vec<&HyprMonitor> = monitors.iter().filter(|m| !m.disabled).collect();
    let new_scale = |m: &HyprMonitor| {
        planned
            .iter()
            .find(|(p, _)| std::ptr::eq(*p, m))
            .map_or(m.scale, |(_, s)| f64::from(*s) / 120.0)
    };
    // Old and new logical sizes, and the new places, by index into `on`.
    let old: Vec<(i32, i32)> = on
        .iter()
        .map(|m| {
            let (w, h) = m.shown();
            (logical(w, m.scale), logical(h, m.scale))
        })
        .collect();
    let new: Vec<(i32, i32)> = on
        .iter()
        .map(|m| {
            let (w, h) = m.shown();
            (logical(w, new_scale(m)), logical(h, new_scale(m)))
        })
        .collect();
    let mut place: Vec<(i32, i32)> = on.iter().map(|m| (m.x, m.y)).collect();
    let movable = |i: usize| !ruled_by_user(on[i], user);
    // Along x: a screen whose left edge was another's right edge.
    let mut by_x: Vec<usize> = (0..on.len()).collect();
    by_x.sort_by_key(|&i| (on[i].x, on[i].y));
    for &i in &by_x {
        if !movable(i) {
            continue;
        }
        let left = by_x.iter().copied().find(|&a| {
            a != i
                && on[a].x + old[a].0 == on[i].x
                && overlaps(on[a].y, old[a].1, on[i].y, old[i].1)
        });
        if let Some(a) = left {
            place[i].0 = place[a].0 + new[a].0;
        }
    }
    // Along y: a screen whose top edge was another's bottom edge.
    let mut by_y: Vec<usize> = (0..on.len()).collect();
    by_y.sort_by_key(|&i| (on[i].y, on[i].x));
    for &i in &by_y {
        if !movable(i) {
            continue;
        }
        let above = by_y.iter().copied().find(|&a| {
            a != i
                && on[a].y + old[a].1 == on[i].y
                && overlaps(on[a].x, old[a].0, on[i].x, old[i].0)
        });
        if let Some(a) = above {
            place[i].1 = place[a].1 + new[a].1;
        }
    }
    let mut out = Vec::new();
    for (i, m) in on.iter().enumerate() {
        let step = planned
            .iter()
            .find(|(p, _)| std::ptr::eq(*p, *m))
            .map(|(_, s)| *s);
        let moved = place[i] != (m.x, m.y);
        let faster = if movable(i) { faster_rate(m) } else { None };
        if step.is_none() && !moved && faster.is_none() {
            continue;
        }
        #[allow(
            clippy::cast_possible_truncation,
            clippy::cast_sign_loss,
            reason = "a scale Hyprland reports is between 0.25 and 10"
        )]
        let current = (m.scale * 120.0).round() as u32;
        out.push(Change {
            monitor: m,
            step: step.unwrap_or(current),
            refresh: faster.unwrap_or(m.refresh_rate),
            x: place[i].0,
            y: place[i].1,
        });
    }
    out
}

/// Whether the spans `[a, a + al)` and `[b, b + bl)` share a pixel.
fn overlaps(a: i32, al: i32, b: i32, bl: i32) -> bool {
    a < b + bl && b < a + al
}

/// The `hyprctl eval` argument that sets one screen's scale and place. The
/// resolution is the one the screen has now (audit RC-21): the scale was
/// computed for it, and a resolution chosen after the config was read
/// stays as it is. The rate is the fastest at that resolution
/// ([`faster_rate`], ADR 0275). The place is
/// [`arrange`]'s. A rotated screen keeps its rotation (audit RX-CL-9): a
/// rule without `transform` would turn it back.
pub fn eval_rule(c: &Change) -> String {
    let m = c.monitor;
    let step = c.step;
    let mut mode = format!("{}x{}", m.width, m.height);
    if c.refresh > 0.0 {
        let mut hz = format!("{:.3}", c.refresh);
        while hz.ends_with('0') {
            hz.pop();
        }
        if hz.ends_with('.') {
            hz.pop();
        }
        let _ = write!(mode, "@{hz}");
    }
    let transform = if m.transform == 0 {
        String::new()
    } else {
        format!(", transform = {}", m.transform)
    };
    format!(
        "hl.monitor({{ output = \"{}\", mode = \"{mode}\", position = \"{}x{}\", scale = {}{transform} }})",
        m.name,
        c.x,
        c.y,
        show(step)
    )
}

/// How long one `hyprctl` call may take before it is stopped.
pub(crate) const HYPRCTL_LIMIT: std::time::Duration = std::time::Duration::from_secs(5);

/// `simurvan monitors apply`: scale the running desktop's screens, except
/// those named in `user` (the user's own rules; see [`ruled_by_user`]).
pub fn apply(dry_run: bool, user: &[String]) -> ExitCode {
    use simurvan_system::Exec as _;
    // Hyprland's socket can hang: each call is stopped after a limit
    // (audit RX-CL-11).
    let hyprctl = simurvan_system::Bounded(HYPRCTL_LIMIT);
    let out = match hyprctl.output("hyprctl", &["-j", "monitors"]) {
        Ok(o) => o,
        Err(e @ simurvan_system::Error::Spawn { .. }) => {
            eprintln!("error: hyprctl: {e}");
            return ExitCode::from(EXIT_IO);
        }
        Err(e) => {
            eprintln!("error: hyprctl monitors: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let monitors: Vec<HyprMonitor> = match serde_json::from_str(&out) {
        Ok(m) => m,
        Err(e) => {
            eprintln!("error: hyprctl monitors: {e}");
            return ExitCode::from(EXIT_FAILED);
        }
    };
    let mut code = ExitCode::SUCCESS;
    let planned = plan(&monitors, &PathBuf::from("/sys"), user);
    for c in arrange(&monitors, &planned, user) {
        let rule = eval_rule(&c);
        // The plan is what a dry run gives.
        let m = c.monitor;
        let line = format!(
            "{}: scale {} at {}x{}, {:.0} Hz\n",
            m.name,
            show(c.step),
            c.x,
            c.y,
            c.refresh
        );
        if let Err(c) = crate::emit_or_say(dry_run, &line) {
            return c;
        }
        if dry_run {
            continue;
        }
        match hyprctl.output("hyprctl", &["eval", &rule]) {
            Ok(o) if o.trim() == "ok" => {}
            Ok(o) => {
                eprintln!("error: hyprctl eval: {}", o.trim());
                code = ExitCode::from(EXIT_FAILED);
            }
            Err(e @ simurvan_system::Error::Spawn { .. }) => {
                eprintln!("error: hyprctl: {e}");
                return ExitCode::from(EXIT_IO);
            }
            Err(e) => {
                eprintln!("error: hyprctl eval: {e}");
                code = ExitCode::from(EXIT_FAILED);
            }
        }
    }
    code
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

    #[test]
    fn a_failed_update_never_says_the_fallback_is_in_place() {
        let mut out = Vec::new();
        let code = apply_fallback(
            "no display",
            "nvidia 10de",
            || ExitCode::from(EXIT_FAILED),
            &mut out,
        );
        let text = String::from_utf8(out).expect("utf8");
        assert_eq!(code, ExitCode::from(EXIT_FAILED));
        assert!(!text.contains("from the next boot"), "{text}");
        assert!(text.contains("not on the boot entries yet"), "{text}");
        // The shell's retry loop stops on a refusal; this is not one.
        assert!(!text.contains("display fallback: not "), "{text}");

        // Kept with a fact that is not the display's skipped (ADR 0131,
        // exit 4): the display fallback is in place, and the unit is fine.
        let mut out = Vec::new();
        let code = apply_fallback(
            "no display",
            "nvidia 10de",
            || ExitCode::from(crate::EXIT_SKIPPED),
            &mut out,
        );
        let text = String::from_utf8(out).expect("utf8");
        assert_eq!(code, ExitCode::SUCCESS);
        assert!(text.contains("from the next boot"), "{text}");

        let mut out = Vec::new();
        let code = apply_fallback("no display", "nvidia 10de", || ExitCode::SUCCESS, &mut out);
        let text = String::from_utf8(out).expect("utf8");
        assert_eq!(code, ExitCode::SUCCESS);
        let applying = text.find("applying").expect("says it is applying");
        let done = text
            .find("from the next boot")
            .expect("says it is in place");
        assert!(applying < done, "{text}");
    }

    fn scale(out: &str, px: (u32, u32), mm: (u32, u32)) -> Option<String> {
        scale_for(out, px, mm).map(show)
    }

    #[test]
    fn desktop_monitors() {
        // 24" 1080p, 27" 1440p: drawn as they are.
        assert_eq!(
            scale("DP-1", (1920, 1080), (531, 299)).as_deref(),
            Some("1")
        );
        assert_eq!(
            scale("DP-1", (2560, 1440), (597, 336)).as_deref(),
            Some("1")
        );
        // 27" 4K: 163 dpi.
        assert_eq!(
            scale("DP-1", (3840, 2160), (597, 336)).as_deref(),
            Some("1.5")
        );
        // 32" 4K: 138 dpi.
        assert_eq!(
            scale("HDMI-A-1", (3840, 2160), (708, 398)).as_deref(),
            Some("1.25")
        );
        // 24" 4K: 185 dpi; 1.75 would cut pixels.
        assert_eq!(
            scale("DP-2", (3840, 2160), (527, 296)).as_deref(),
            Some("1.666667")
        );
    }

    #[test]
    fn laptop_panels() {
        // 15.6" 1080p.
        assert_eq!(
            scale("eDP-1", (1920, 1080), (344, 194)).as_deref(),
            Some("1")
        );
        // 14" 1080p.
        assert_eq!(
            scale("eDP-1", (1920, 1080), (309, 174)).as_deref(),
            Some("1.25")
        );
        // 14" 2880x1800: 1.75 would cut pixels, so 5/3 (1728x1080).
        assert_eq!(
            scale("eDP-1", (2880, 1800), (302, 189)).as_deref(),
            Some("1.666667")
        );
        // 13.3" 2560x1600.
        assert_eq!(
            scale("eDP-1", (2560, 1600), (286, 179)).as_deref(),
            Some("1.666667")
        );
    }

    #[test]
    fn the_same_size_is_bigger_on_a_laptop_panel() {
        let mm = (309, 174);
        assert_eq!(scale("eDP-1", (1920, 1080), mm).as_deref(), Some("1.25"));
        assert_eq!(scale("HDMI-A-1", (1920, 1080), mm).as_deref(), Some("1.5"));
    }

    #[test]
    fn unknown_or_impossible_sizes_keep_hyprlands_scale() {
        assert_eq!(scale_for("Virtual-1", (1280, 800), (0, 0)), None);
        // A TV reporting its aspect ratio (16x9 cm).
        assert_eq!(scale_for("HDMI-A-1", (1920, 1080), (160, 90)), None);
        assert_eq!(scale_for("HDMI-A-1", (1920, 1080), (16, 9)), None);
        // A size whose shape is not the picture's.
        assert_eq!(scale_for("DP-1", (1920, 1080), (400, 400)), None);
        assert_eq!(scale_for("DP-1", (0, 0), (531, 299)), None);
    }

    #[test]
    fn every_scale_keeps_whole_pixels_and_never_goes_below_one() {
        for &(w, h) in &[
            (1366, 768),
            (1920, 1200),
            (2256, 1504),
            (3000, 2000),
            (5120, 2880),
        ] {
            for mm in [(200u32, 120u32), (300, 190), (600, 340), (1200, 700)] {
                if let Some(s) = scale_for("eDP-1", (w, h), mm) {
                    assert!(s >= 120, "{w}x{h} {mm:?}");
                    assert_eq!((w * 120) % s, 0, "{w}x{h} at {s}");
                    assert_eq!((h * 120) % s, 0, "{w}x{h} at {s}");
                }
            }
        }
        // 1366x768 has no valid fractional step: always 1.
        assert_eq!(scale_for("eDP-1", (1366, 768), (256, 144)), Some(120));
    }

    #[test]
    fn shows_scales_as_hyprland_reads_them() {
        assert_eq!(show(120), "1");
        assert_eq!(show(240), "2");
        assert_eq!(show(150), "1.25");
        assert_eq!(show(160), "1.333333");
        assert_eq!(show(192), "1.6");
    }

    fn edid(cm: (u8, u8), dtd_mm: (u16, u16)) -> Vec<u8> {
        let mut e = vec![0u8; 128];
        e[..8].copy_from_slice(&[0, 255, 255, 255, 255, 255, 255, 0]);
        e[21] = cm.0;
        e[22] = cm.1;
        e[54] = 0x01;
        e[55] = 0x1d;
        let [wl, wh] = dtd_mm.0.to_le_bytes();
        let [hl, hh] = dtd_mm.1.to_le_bytes();
        e[66] = wl;
        e[67] = hl;
        e[68] = (wh << 4) | (hh & 0x0f);
        e
    }

    #[test]
    fn edid_size_from_the_base_block_then_the_timing() {
        assert_eq!(edid_mm(&edid((60, 34), (597, 336))), Some((600, 340)));
        assert_eq!(edid_mm(&edid((0, 0), (597, 336))), Some((597, 336)));
        assert_eq!(edid_mm(&[0u8; 128]), None);
        assert_eq!(edid_mm(&[0u8; 10]), None);
    }

    #[test]
    fn edid_size_takes_the_timing_s_millimetres_when_they_agree() {
        // ADR 0321: a 27-inch 4K screen, 597 x 336 mm, says 60 x 34 cm.
        assert_eq!(edid_size(&edid((60, 34), (597, 336))), Some((597, 336)));
        // A timing that says an aspect ratio, not a size: the base block.
        assert_eq!(edid_size(&edid((60, 34), (16, 9))), Some((600, 340)));
        // No base size (a projector's 0 x 0, or an aspect ratio in it).
        assert_eq!(edid_size(&edid((0, 0), (597, 336))), Some((597, 336)));
        assert_eq!(edid_size(&edid((0, 0), (0, 0))), None);
        assert_eq!(edid_size(&edid((60, 34), (0, 0))), Some((600, 340)));
        assert_eq!(edid_size(&[0u8; 128]), None);
        assert_eq!(edid_size(&[0u8; 10]), None);
    }

    fn fake_sys(
        t: &Path,
        card: &str,
        driver: &str,
        vendor: &str,
        screens: &[(&str, &str, &str, Option<Vec<u8>>)],
    ) {
        let dev = t.join(format!("sys/class/drm/{card}/device"));
        std::fs::create_dir_all(&dev).unwrap();
        let drv = t.join(format!("sys/bus/pci/drivers/{driver}"));
        std::fs::create_dir_all(&drv).unwrap();
        std::os::unix::fs::symlink(&drv, dev.join("driver")).unwrap();
        std::fs::write(dev.join("vendor"), format!("{vendor}\n")).unwrap();
        for (out, status, modes, e) in screens {
            let d = t.join(format!("sys/class/drm/{card}-{out}"));
            std::fs::create_dir_all(&d).unwrap();
            std::fs::write(d.join("status"), format!("{status}\n")).unwrap();
            std::fs::write(d.join("modes"), modes).unwrap();
            if let Some(e) = e {
                std::fs::write(d.join("edid"), e).unwrap();
            }
        }
    }

    fn pci_display(t: &Path, slot: &str, ids: (&str, &str), driver: Option<&str>) {
        let dev = t.join(format!("sys/bus/pci/devices/{slot}"));
        std::fs::create_dir_all(&dev).unwrap();
        std::fs::write(dev.join("class"), "0x030000\n").unwrap();
        std::fs::write(dev.join("vendor"), format!("{}\n", ids.0)).unwrap();
        std::fs::write(dev.join("device"), format!("{}\n", ids.1)).unwrap();
        if let Some(d) = driver {
            let drv = t.join(format!("sys/bus/pci/drivers/{d}"));
            std::fs::create_dir_all(&drv).unwrap();
            std::os::unix::fs::symlink(&drv, dev.join("driver")).unwrap();
        }
    }

    #[test]
    fn the_display_fallback_is_only_for_what_it_mends() {
        use simurvan_system::display::Cause::{GlesBelow3, NoDisplay};
        let t = tempfile::tempdir().unwrap();
        let sys = t.path().join("sys");
        // A NIC is not a display controller.
        let nic = sys.join("bus/pci/devices/0000:00:03.0");
        std::fs::create_dir_all(&nic).unwrap();
        std::fs::write(nic.join("class"), "0x020000\n").unwrap();
        let none = display_refusal(&sys, NoDisplay, "quiet");
        assert!(none.is_some_and(|w| w.contains("no display controller")));
        // QEMU's VMware SVGA once vmwgfx refused it: no card, no fb.
        pci_display(t.path(), "0000:00:02.0", ("0x15ad", "0x0405"), None);
        assert_eq!(
            pci_displays(&sys),
            vec!["no driver 0x15ad:0x0405".to_owned()]
        );
        assert_eq!(display_refusal(&sys, NoDisplay, "root=x quiet"), None);
        assert!(
            display_refusal(&sys, NoDisplay, "root=x nomodeset")
                .is_some_and(|w| w.contains("already"))
        );
        assert!(
            display_refusal(&sys, GlesBelow3, "quiet").is_some_and(|w| w.contains("no DRM card"))
        );
        // fbcon (the console's device) is always there: not a picture.
        std::fs::create_dir_all(sys.join("class/graphics/fbcon")).unwrap();
        assert_eq!(display_refusal(&sys, NoDisplay, "quiet"), None);
        // An fbdev framebuffer shows the text login: nothing missing.
        std::fs::create_dir_all(sys.join("class/graphics/fb0")).unwrap();
        assert!(
            display_refusal(&sys, NoDisplay, "quiet")
                .is_some_and(|w| w.contains("a display is there"))
        );
        std::fs::remove_dir_all(sys.join("class/graphics/fb0")).unwrap();
        // A GPU whose driver gives no OpenGL ES 3.0 (GMA 4500).
        fake_sys(t.path(), "card0", "i915", "0x8086", &[]);
        assert_eq!(display_refusal(&sys, GlesBelow3, "quiet"), None);
        assert!(display_refusal(&sys, NoDisplay, "quiet").is_some());
        // On the firmware's framebuffer already: nothing left to keep off.
        let u = tempfile::tempdir().unwrap();
        fake_sys(u.path(), "card0", "simple-framebuffer", "", &[]);
        let usys = u.path().join("sys");
        assert!(
            display_refusal(&usys, GlesBelow3, "quiet").is_some_and(|w| w.contains("firmware"))
        );
    }

    #[test]
    fn detect_writes_the_machine_layer() {
        let t = tempfile::tempdir().unwrap();
        fake_sys(
            t.path(),
            "card1",
            "i915",
            "0x8086",
            &[
                (
                    "eDP-1",
                    "connected",
                    "1920x1080\n1280x720\n",
                    Some(edid((31, 17), (309, 174))),
                ),
                ("HDMI-A-1", "disconnected", "", None),
                (
                    "DP-1",
                    "connected",
                    "3840x2160\n",
                    Some(edid((60, 34), (597, 336))),
                ),
            ],
        );
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        let lua = std::fs::read_to_string(t.path().join("etc/simurvan/monitors.lua")).unwrap();
        assert!(lua.starts_with(MARKER));
        assert!(
            lua.contains(
                "output = \"eDP-1\", mode = \"preferred\", position = \"auto\", scale = 1.25"
            ),
            "{lua}"
        );
        assert!(
            lua.contains(
                "output = \"DP-1\", mode = \"preferred\", position = \"auto\", scale = 1.5"
            ),
            "{lua}"
        );
        assert!(!lua.contains("HDMI-A-1"));
        let env = std::fs::read_to_string(t.path().join("etc/simurvan/env.lua")).unwrap();
        assert!(env.contains("Nothing needed") && !env.contains("no_hardware_cursors"));
        let client = std::fs::read_to_string(t.path().join("etc/simurvan/client.env")).unwrap();
        assert!(
            client.contains("# Nothing needed.") && !client.contains('='),
            "{client}"
        );
        let txt0 = std::fs::read_to_string(t.path().join("etc/simurvan/machine.txt")).unwrap();
        assert!(!txt0.contains("quirk"), "{txt0}");
        let txt = std::fs::read_to_string(t.path().join("etc/simurvan/machine.txt")).unwrap();
        assert!(txt.contains("gpu\tcard1\ti915\t0x8086"), "{txt}");
        assert!(
            txt.contains("screen\teDP-1\t1920x1080\t310x170mm\tscale 1.25"),
            "{txt}"
        );
    }

    #[test]
    fn vmware_gets_software_rendering() {
        let t = tempfile::tempdir().unwrap();
        fake_sys(
            t.path(),
            "card0",
            "vmwgfx",
            "0x15ad",
            &[("Virtual-1", "connected", "1280x800\n", None)],
        );
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        let env = std::fs::read_to_string(t.path().join("etc/simurvan/env.lua")).unwrap();
        assert!(env.contains("no_hardware_cursors = true"));
        // Hyprland itself never draws in software: with
        // LIBGL_ALWAYS_SOFTWARE it has no renderer (aquamarine #360).
        for (k, _) in CLIENT_SOFTWARE {
            assert!(!env.contains(&format!("hl.env(\"{k}\"")), "{env}");
        }
        let client = std::fs::read_to_string(t.path().join("etc/simurvan/client.env")).unwrap();
        assert!(client.starts_with(MARKER_TXT), "{client}");
        let lines: Vec<&str> = client.lines().filter(|l| !l.starts_with('#')).collect();
        assert_eq!(
            lines,
            [
                "LIBGL_ALWAYS_SOFTWARE=1",
                "QT_QUICK_BACKEND=software",
                "GSK_RENDERER=cairo"
            ]
        );
        let txt = std::fs::read_to_string(t.path().join("etc/simurvan/machine.txt")).unwrap();
        assert!(
            txt.contains("quirk\tvmwgfx: clients draw in software"),
            "{txt}"
        );
        let lua = std::fs::read_to_string(t.path().join("etc/simurvan/monitors.lua")).unwrap();
        assert!(
            lua.contains("Virtual-1: 1280x800 px, size unknown") && !lua.contains("hl.monitor(")
        );
    }

    /// Every display QEMU gives the ISO E2E's GPU matrix has no 3D there,
    /// and the job holds machine.txt's `render` line to Mesa's renderer
    /// (llvmpipe) on each (tests/e2e/gpu-guest.sh, ADR 0050).
    #[test]
    fn how_each_card_draws_is_said_ahead() {
        let render = |driver: &str, features: Option<&str>| {
            let t = tempfile::tempdir().unwrap();
            fake_sys(t.path(), "card0", driver, "0x1234", &[]);
            if let Some(f) = features {
                let v = t.path().join("sys/class/drm/card0/device/virtio1");
                std::fs::create_dir_all(&v).unwrap();
                std::fs::write(v.join("features"), format!("{f}\n")).unwrap();
            }
            let txt = machine_txt(&[], &gpus(&t.path().join("sys")), &[]);
            txt.lines()
                .find(|l| l.starts_with("render\t"))
                .unwrap_or_default()
                .to_owned()
        };
        for d in ["bochs-drm", "qxl", "simple-framebuffer", "cirrus-qemu"] {
            assert_eq!(
                render(d, None),
                format!(
                    "render\tcard0\tsoftware\t{d} has no 3D driver: Mesa draws with llvmpipe (the CPU)"
                )
            );
        }
        // virtio-vga and virtio-gpu-pci without virgl, then with it.
        let no_virgl = "0100000000000000000000000000000000000000000000000000000000000000";
        assert_eq!(
            render("virtio-pci", Some(no_virgl)),
            "render\tcard0\tsoftware\tvirtio-pci has no 3D (virtio_gpu without virgl): Mesa draws with llvmpipe (the CPU)"
        );
        let virgl = "1100000000000000000000000000000000000000000000000000000000000000";
        assert_eq!(
            render("virtio-pci", Some(virgl)),
            "render\tcard0\tgpu\tvirtio-pci"
        );
        // A GPU with its own 3D driver, and vmwgfx (Mesa's SVGA3D): never
        // claimed as software.
        for d in ["i915", "amdgpu", "nouveau", "nvidia", "vmwgfx"] {
            assert_eq!(render(d, None), format!("render\tcard0\tgpu\t{d}"));
        }
        // The virtio device itself as the card's device (virtio-mmio).
        let t = tempfile::tempdir().unwrap();
        let dev = t.path().join("virtio0");
        std::fs::create_dir_all(&dev).unwrap();
        std::fs::write(dev.join("features"), format!("{virgl}\n")).unwrap();
        assert!(!draws_in_software(&dev, "virtio_gpu"));
        std::fs::write(dev.join("features"), format!("{no_virgl}\n")).unwrap();
        assert!(draws_in_software(&dev, "virtio_gpu"));
    }

    #[test]
    fn the_admins_file_is_kept() {
        let t = tempfile::tempdir().unwrap();
        fake_sys(t.path(), "card0", "vmwgfx", "0x15ad", &[]);
        let p = t.path().join("etc/simurvan/env.lua");
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, "-- mine\n").unwrap();
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert_eq!(std::fs::read_to_string(&p).unwrap(), "-- mine\n");
        // Ours is replaced when the machine changes.
        let m = t.path().join("etc/simurvan/monitors.lua");
        std::fs::write(&m, format!("{MARKER} old\n")).unwrap();
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert!(
            std::fs::read_to_string(&m)
                .unwrap()
                .contains("Machine layer")
        );
    }

    /// A power cut right after a boot that wrote the machine layer can leave
    /// a file empty. It used to be taken as the admin's ("kept") and never
    /// written again, so scaling and GPU quirks stopped following the
    /// hardware for good. An empty or blank file is ours.
    #[test]
    fn an_empty_file_left_by_a_power_cut_is_written_again() {
        let t = tempfile::tempdir().expect("temp dir");
        fake_sys(t.path(), "card0", "vmwgfx", "0x15ad", &[]);
        let etc = t.path().join("etc/simurvan");
        std::fs::create_dir_all(&etc).expect("mkdir");
        std::fs::write(etc.join("monitors.lua"), "").expect("write");
        std::fs::write(etc.join("client.env"), " \n\n").expect("write");
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        let lua = std::fs::read_to_string(etc.join("monitors.lua")).expect("read");
        assert!(lua.starts_with(MARKER), "{lua:?}");
        let env = std::fs::read_to_string(etc.join("client.env")).expect("read");
        assert!(env.starts_with(MARKER_TXT), "{env:?}");
    }

    /// A write that fails leaves no temp file behind in `/etc/simurvan`.
    #[test]
    fn a_failed_write_leaves_no_temp_file() {
        let t = tempfile::tempdir().expect("temp dir");
        let etc = t.path().join("etc/simurvan");
        // A non-empty directory where the file goes: the rename fails.
        std::fs::create_dir_all(etc.join("monitors.lua/x")).expect("mkdir");
        assert!(write_ours(&etc.join("monitors.lua"), &format!("{MARKER}\n")).is_err());
        let left: Vec<String> = std::fs::read_dir(&etc)
            .expect("read dir")
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(left, ["monitors.lua"]);
    }

    /// Audit UI-7, ADR 0138: the Persian date was every machine's default.
    /// The shell's own default is the Gregorian date now, and the machine
    /// layer asks for the Persian one only in Asia/Tehran's time zone,
    /// following the zone at every boot; an admin's bar.json is kept.
    #[test]
    fn the_persian_date_is_only_for_a_machine_in_tehrans_time_zone() {
        let system = include_str!("../../../shell/settings/bar.json");
        assert!(system.contains("\"date\": \"gregorian\""), "{system}");
        let t = tempfile::tempdir().unwrap();
        let etc = t.path().join("etc");
        std::fs::create_dir_all(etc.join("simurvan")).unwrap();
        let bar = etc.join("simurvan/bar.json");
        let date = || -> String {
            let text = std::fs::read_to_string(&bar).unwrap();
            let v: serde_json::Value = serde_json::from_str(&text).expect("JSON");
            v["date"].as_str().unwrap_or_default().to_owned()
        };
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert_eq!(date(), "gregorian", "no /etc/localtime");
        std::os::unix::fs::symlink("../usr/share/zoneinfo/Asia/Tehran", etc.join("localtime"))
            .unwrap();
        assert_eq!(time_zone(t.path()).as_deref(), Some("Asia/Tehran"));
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert_eq!(date(), "jalali");
        std::fs::remove_file(etc.join("localtime")).unwrap();
        std::os::unix::fs::symlink("/usr/share/zoneinfo/Europe/Berlin", etc.join("localtime"))
            .unwrap();
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert_eq!(
            date(),
            "gregorian",
            "the zone changed: followed at the next boot"
        );
        std::fs::write(&bar, "{\"date\": \"jalali\"}\n").unwrap();
        assert_eq!(detect(t.path()), ExitCode::SUCCESS);
        assert_eq!(date(), "jalali", "the admin's own file is kept");
    }

    #[test]
    fn a_forced_start_and_detect_use_the_same_client_set() {
        // bin/client-env carries the same set for a start the watchdog
        // forced into software rendering (ADR 0036).
        let script = include_str!("../../../system/usr/share/simurvan/bin/client-env");
        for (k, v) in CLIENT_SOFTWARE {
            assert!(
                script.contains(&format!("{k}={v}")),
                "client-env lacks {k}={v}"
            );
        }
    }

    #[test]
    fn machine_txt_names_each_nvidia_gpus_driver_class() {
        // ADR 0053: from PCI, so a GPU nothing binds (no DRM card) is said.
        let t = tempfile::tempdir().unwrap();
        pci_display(t.path(), "0000:01:00.0", ("0x10de", "0x1b80"), None);
        pci_display(
            t.path(),
            "0000:02:00.0",
            ("0x10de", "0x2b85"),
            Some("nvidia"),
        );
        pci_display(
            t.path(),
            "0000:03:00.0",
            ("0x10de", "0x1184"),
            Some("nouveau"),
        );
        let nv = nvidia::found(t.path(), "x86_64");
        let txt = machine_txt(&[], &[], &nv);
        let lines: Vec<&str> = txt.lines().filter(|l| l.starts_with("nvidia\t")).collect();
        assert_eq!(
            lines,
            [
                "nvidia\t0000:01:00.0\t10de:1b80\tnvidia-maxwell-pascal-volta\tNVIDIA's 580 legacy driver (nvidia-580xx, [simurvan-nonfree])\tbound: no driver",
                "nvidia\t0000:02:00.0\t10de:2b85\tnvidia-turing-and-newer\tnvidia-open (NVIDIA's open kernel modules)\tbound: nvidia",
                "nvidia\t0000:03:00.0\t10de:1184\tnvidia-nouveau\tnouveau (the kernel's own driver)\tbound: nouveau",
            ]
        );
        // No NVIDIA GPU, no line.
        let t = tempfile::tempdir().unwrap();
        pci_display(t.path(), "0000:00:02.0", ("0x8086", "0x9a49"), Some("i915"));
        assert_eq!(nvidia::found(t.path(), "x86_64"), Vec::new());
    }

    #[test]
    fn compute_is_named_never_installed() {
        let g = |driver: &str, vendor: &str| Gpu {
            card: "card0".into(),
            driver: driver.into(),
            vendor: vendor.into(),
            software: false,
        };
        assert_eq!(compute(&[g("i915", "0x8086")]), Vec::<&str>::new());
        assert!(compute(&[g("nouveau", "0x10de")])[0].starts_with("nvidia"));
        assert!(compute(&[g("amdgpu", "0x1002")])[0].starts_with("amd"));
    }

    #[test]
    fn plan_from_hyprctl() {
        let t = tempfile::tempdir().unwrap();
        fake_sys(
            t.path(),
            "card0",
            "virtio-pci",
            "0x1af4",
            &[(
                "Virtual-1",
                "connected",
                "2560x1440\n",
                Some(edid((60, 34), (0, 0))),
            )],
        );
        let json = r#"[
          {"id":0,"name":"DP-1","width":3840,"height":2160,"physicalWidth":600,"physicalHeight":340,"scale":1.00,"disabled":false},
          {"id":1,"name":"eDP-1","width":1920,"height":1080,"physicalWidth":309,"physicalHeight":174,"scale":1.25,"disabled":false},
          {"id":2,"name":"Virtual-1","width":3840,"height":2160,"physicalWidth":0,"physicalHeight":0,"scale":1.00,"disabled":false},
          {"id":3,"name":"HDMI-A-1","width":1920,"height":1080,"physicalWidth":0,"physicalHeight":0,"scale":1.00,"disabled":false},
          {"id":4,"name":"DP-2","width":3840,"height":2160,"physicalWidth":600,"physicalHeight":340,"scale":1.00,"disabled":true}
        ]"#;
        let m: Vec<HyprMonitor> = serde_json::from_str(json).unwrap();
        let p = plan(&m, &t.path().join("sys"), &[]);
        // DP-1 changes, eDP-1 is already right, Virtual-1 gets its size
        // from sysfs, HDMI-A-1 has none, DP-2 is off.
        let names: Vec<_> = p.iter().map(|(m, s)| (m.name.as_str(), *s)).collect();
        assert_eq!(names, vec![("DP-1", 180), ("Virtual-1", 180)]);
        // hyprctl gave no refresh rate or place: the mode alone, at 0x0.
        let c = Change {
            monitor: p[0].0,
            step: 180,
            refresh: 0.0,
            x: 0,
            y: 0,
        };
        assert_eq!(
            eval_rule(&c),
            "hl.monitor({ output = \"DP-1\", mode = \"3840x2160\", position = \"0x0\", scale = 1.5 })"
        );
    }

    /// Two screens as `hyprctl -j monitors` lists them: a laptop panel at a
    /// mode and place the user chose, and a 27" 4K monitor right of it at
    /// 60 Hz, not its preferred rate. Both differ from the scale their
    /// size asks for.
    fn two_screens() -> Vec<HyprMonitor> {
        serde_json::from_str(
            r#"[
          {"id":0,"name":"eDP-1","description":"BOE 0x0BCA","width":2560,"height":1600,"refreshRate":165.00000,"x":0,"y":0,"physicalWidth":302,"physicalHeight":189,"scale":1.25,"disabled":false},
          {"id":1,"name":"DP-1","description":"Dell Inc. DELL U2723QE 1234","width":3840,"height":2160,"refreshRate":59.99700,"x":2048,"y":0,"physicalWidth":600,"physicalHeight":340,"scale":1.00,"disabled":false}
        ]"#,
        )
        .unwrap()
    }

    fn rules(m: &[HyprMonitor], user: &[String]) -> Vec<String> {
        let t = tempfile::tempdir().unwrap();
        let p = plan(m, &t.path().join("sys"), user);
        arrange(m, &p, user).iter().map(eval_rule).collect()
    }

    /// A 15.6" 1080p laptop panel whose EDID prefers 60 Hz though it
    /// offers 144 Hz, with a lower resolution offered faster still.
    fn fast_panel(at: f64) -> Vec<HyprMonitor> {
        serde_json::from_str(&format!(
            r#"[{{"id":0,"name":"eDP-1","description":"AUO 0x82ED","width":1920,"height":1080,"refreshRate":{at},"x":0,"y":0,"physicalWidth":344,"physicalHeight":194,"scale":1.00,"disabled":false,
              "availableModes":["1920x1080@144.00Hz","1920x1080@60.01Hz","1920x1080@48.00Hz","1280x720@165.00Hz"]}}]"#
        ))
        .unwrap()
    }

    #[test]
    fn a_screen_runs_at_its_fastest_rate_at_its_own_resolution() {
        // ADR 0275: the rate goes up, the resolution never changes, and
        // a faster rate at another resolution is not taken.
        let m = fast_panel(60.01);
        assert_eq!(faster_rate(&m[0]), Some(144.0));
        let r = rules(&m, &[]);
        assert_eq!(r.len(), 1, "{r:?}");
        assert!(r[0].contains("mode = \"1920x1080@144\""), "{r:?}");
        // Already at its fastest: no rule, nothing reapplied.
        let m = fast_panel(144.0);
        assert_eq!(faster_rate(&m[0]), None);
        assert_eq!(rules(&m, &[]), Vec::<String>::new());
        // The same rate written another way is not a change.
        let m = fast_panel(143.9);
        assert_eq!(faster_rate(&m[0]), None);
    }

    #[test]
    fn the_users_own_rule_keeps_its_rate() {
        let m = fast_panel(60.01);
        assert_eq!(rules(&m, &["eDP-1".into()]), Vec::<String>::new());
        assert_eq!(rules(&m, &["desc:AUO".into()]), Vec::<String>::new());
    }

    #[test]
    fn modes_that_do_not_parse_are_passed_over() {
        let mut m = fast_panel(60.0);
        m[0].available_modes = vec![
            "garbage".into(),
            "1920x1080@fastHz".into(),
            "1920x@90Hz".into(),
            "1920x1080@NaNHz".into(),
        ];
        assert_eq!(faster_rate(&m[0]), None);
    }

    #[test]
    fn apply_keeps_each_screens_current_mode() {
        // Audit RC-21: the rule used to say mode = "preferred", position =
        // "auto", undoing a chosen mode on every hot-plug and reload.
        let r = rules(&two_screens(), &[]);
        assert!(r[0].contains("mode = \"2560x1600@165\""), "{r:?}");
        assert!(r[1].contains("mode = \"3840x2160@59.997\""), "{r:?}");
    }

    #[test]
    fn a_neighbour_stays_beside_a_screen_whose_scale_changed() {
        // Audit RC-21 follow-up: eDP-1 at 1.25 is 2048 logical px wide and
        // DP-1 starts there. At 1.6 eDP-1 is 1600 wide; DP-1 left at 2048
        // opened a 448 px gap the pointer could not cross.
        assert_eq!(
            rules(&two_screens(), &[]),
            [
                "hl.monitor({ output = \"eDP-1\", mode = \"2560x1600@165\", position = \"0x0\", scale = 1.6 })",
                "hl.monitor({ output = \"DP-1\", mode = \"3840x2160@59.997\", position = \"1600x0\", scale = 1.5 })",
            ]
        );
    }

    #[test]
    fn a_rotated_screen_keeps_its_rotation_and_its_neighbour() {
        // Audit RX-CL-9: eDP-1 is turned a quarter (transform 1), so at 2.0
        // it is 800 logical px wide and DP-1 starts there. The rule dropped
        // the rotation, and the neighbour maths took 1280 as its width, so
        // DP-1 was not seen beside it and stayed at 800 when eDP-1 grew
        // to 1200.
        let m: Vec<HyprMonitor> = serde_json::from_str(
            r#"[
          {"name":"eDP-1","width":2560,"height":1600,"x":0,"y":0,"physicalWidth":344,"physicalHeight":215,"scale":2.0,"transform":1},
          {"name":"DP-1","width":1920,"height":1080,"x":800,"y":0,"physicalWidth":527,"physicalHeight":296,"scale":1.0}
        ]"#,
        )
        .unwrap();
        let t = tempfile::tempdir().unwrap();
        let p = plan(&m, &t.path().join("sys"), &[]);
        let r: Vec<String> = arrange(&m, &p, &[]).iter().map(eval_rule).collect();
        assert_eq!(r.len(), 2, "{r:?}");
        assert!(
            r[0].contains("output = \"eDP-1\"") && r[0].ends_with(", transform = 1 })"),
            "{r:?}"
        );
        assert!(
            r[1].contains("output = \"DP-1\"") && r[1].contains("position = \"1200x0\""),
            "{r:?}"
        );
        assert!(!r[1].contains("transform"), "{r:?}");
    }

    #[test]
    fn a_row_of_three_and_a_column_follow_along() {
        // eDP-1 grows (2 -> 1.333333: 1280 -> 1920 wide, 800 -> 1200
        // tall); DP-1 right of it and HDMI-A-1 right of DP-1 both move by
        // 640; DP-2 below eDP-1 moves down by 400. DP-1, HDMI-A-1 and
        // DP-2 are already at their scale: they only move, at it.
        let m: Vec<HyprMonitor> = serde_json::from_str(
            r#"[
          {"name":"eDP-1","width":2560,"height":1600,"x":0,"y":0,"physicalWidth":344,"physicalHeight":215,"scale":2.0},
          {"name":"DP-1","width":1920,"height":1080,"x":1280,"y":0,"physicalWidth":527,"physicalHeight":296,"scale":1.0},
          {"name":"HDMI-A-1","width":1920,"height":1080,"x":3200,"y":0,"physicalWidth":527,"physicalHeight":296,"scale":1.0},
          {"name":"DP-2","width":1920,"height":1080,"x":0,"y":800,"physicalWidth":527,"physicalHeight":296,"scale":1.0}
        ]"#,
        )
        .unwrap();
        let t = tempfile::tempdir().unwrap();
        let p = plan(&m, &t.path().join("sys"), &[]);
        let steps: Vec<_> = p.iter().map(|(m, s)| (m.name.as_str(), *s)).collect();
        assert_eq!(steps, [("eDP-1", 160)], "the fixture's premise");
        let places: Vec<_> = arrange(&m, &p, &[])
            .iter()
            .map(|c| (c.monitor.name.as_str(), c.step, c.x, c.y))
            .collect();
        assert_eq!(
            places,
            [
                ("eDP-1", 160, 0, 0),
                ("DP-1", 120, 1920, 0),
                ("HDMI-A-1", 120, 3840, 0),
                ("DP-2", 120, 0, 1200),
            ]
        );
    }

    #[test]
    fn the_users_screen_is_never_moved_and_a_lone_screen_stays() {
        // DP-1 is the user's (its own rule says where it goes): eDP-1 is
        // scaled, DP-1 stays at 2048. A screen apart from the others (not
        // touching any edge) keeps its place.
        let r = rules(&two_screens(), &["DP-1".to_owned()]);
        assert_eq!(
            r,
            [
                "hl.monitor({ output = \"eDP-1\", mode = \"2560x1600@165\", position = \"0x0\", scale = 1.6 })"
            ]
        );
        let mut apart = two_screens();
        apart[1].x = 5000;
        let r = rules(&apart, &[]);
        assert!(r[1].contains("position = \"5000x0\""), "{r:?}");
    }

    #[test]
    fn a_screen_with_the_users_own_rule_is_never_scaled() {
        // Audit UI-2: the user's line in ~/.config/simurvan/monitors.lua
        // was replaced a moment after every login and every save.
        let t = tempfile::tempdir().unwrap();
        let sys = t.path().join("sys");
        let m = two_screens();
        let names = |user: &[&str]| -> Vec<String> {
            let user: Vec<String> = user.iter().map(|s| (*s).to_owned()).collect();
            plan(&m, &sys, &user)
                .iter()
                .map(|(m, _)| m.name.clone())
                .collect()
        };
        assert_eq!(names(&[]), ["eDP-1", "DP-1"]);
        assert_eq!(names(&["eDP-1"]), ["DP-1"]);
        assert_eq!(names(&["desc:Dell Inc. DELL U2723QE"]), ["eDP-1"]);
        assert_eq!(names(&["eDP-1", "DP-1"]), Vec::<String>::new());
        // Hyprland's rule for every screen ("") is the user's for all.
        assert_eq!(names(&[""]), Vec::<String>::new());
        // Another screen's rule, or a bare "desc:", names neither.
        assert_eq!(names(&["HDMI-A-1", "desc:", "desc:LG"]), ["eDP-1", "DP-1"]);
    }
}
