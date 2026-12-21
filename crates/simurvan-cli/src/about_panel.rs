//! What the About room reads beyond ADR 0218's rows (ADR 0257): the
//! channel, the build, when the system was installed and last updated,
//! how many packages it holds, the versions of the desktop's own parts,
//! memory in use, and the hardware as it really is: every screen, every
//! graphics card (and which shows the screens), the processor's sockets and
//! cores, each battery, the kind of computer, a virtual machine's
//! hypervisor and the other internal drives. Each is read from the machine
//! once, when asked (`simurvan system about`); a value the machine does not
//! give is left empty, zero or `null`, and the room leaves its row out.
//! Nothing is guessed.

use serde::Serialize;
use std::path::Path;

/// pacman's database of what is installed, one folder per package.
pub const LOCAL_DB: &str = "/var/lib/pacman/local";
/// Written once by the installer when an install is whole (ADR 0039).
pub const INSTALLED_MARK: &str = "/var/lib/simurvan/installed";
/// The PCI ID list (hwdata), for a card `lspci` did not name.
pub const PCI_IDS: &str = "/usr/share/hwdata/pci.ids";

/// One screen as the About room shows it.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct AboutScreen {
    /// The connector (`eDP-1`).
    pub name: String,
    /// Make and model, when the screen names them.
    pub title: String,
    pub width: u32,
    pub height: u32,
    /// Hz, to two places (143.97).
    pub refresh: f64,
    /// The scale (1.5).
    pub scale: f64,
    /// The computer's own panel (`eDP`, `LVDS`, `DSI`), not a screen
    /// plugged into it.
    pub builtin: bool,
    /// Its diagonal in inches, from the size the screen reports; 0 when it
    /// reports none.
    pub inches: f64,
}

/// One graphics card as the About room shows it.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct AboutGpu {
    /// "Intel Iris Xe Graphics", as the PCI ID list names it.
    pub name: String,
    /// The kernel driver that took it (`i915`), empty when none did.
    pub driver: String,
    /// Its own memory, only where the driver says it (amdgpu).
    pub vram_bytes: u64,
    /// The firmware showed its start screen on this card (`boot_vga`).
    pub boot: bool,
    /// The connectors with a screen plugged in (`eDP-1`): this card shows
    /// those screens.
    pub screens: Vec<String>,
    /// No 3D driver for it: drawing is done on the processor.
    pub software: bool,
}

/// One battery of the computer (not a mouse's or a headset's).
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct AboutBattery {
    /// `BAT0`.
    pub name: String,
    pub maker: String,
    pub model: String,
    /// `Li-ion`.
    pub technology: String,
    /// What it holds when full, of what it held new, in percent.
    pub health_percent: Option<u32>,
    /// Charged now, in percent.
    pub charge_percent: Option<u32>,
    /// Charge cycles, when the battery counts them.
    pub cycles: Option<u32>,
    /// `Charging`, `Discharging`, `Full`, `Not charging`.
    pub status: String,
}

/// Another internal drive that is mounted (besides `/`).
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct AboutDrive {
    pub mount: String,
    pub total_bytes: u64,
    pub free_bytes: u64,
}

/// The channel the `[simurvan]` repository of pacman.conf follows: the last
/// part of its first `Server` (`.../download/testing` or
/// `.../download/testing-aarch64`), when it is one Simurvan publishes.
pub fn channel(pacman_conf: &str) -> String {
    let mut inside = false;
    for l in pacman_conf.lines() {
        let l = l.trim();
        if l.starts_with('[') {
            inside = l == "[simurvan]";
            continue;
        }
        if !inside {
            continue;
        }
        let Some(url) = l
            .strip_prefix("Server")
            .map(str::trim_start)
            .and_then(|r| r.strip_prefix('='))
        else {
            continue;
        };
        let last = url.trim().trim_end_matches('/').rsplit('/').next();
        let name = last.and_then(|s| s.split('-').next()).unwrap_or_default();
        return if matches!(name, "stable" | "testing" | "nightly") {
            name.to_owned()
        } else {
            String::new()
        };
    }
    String::new()
}

/// A package folder's name (`hyprland-0.52.1-1`, `vim-2:9.1-1`) as the
/// package's name and version (`pkgver-pkgrel`).
pub fn package_of(folder: &str) -> Option<(&str, &str)> {
    let (rest, rel) = folder.rsplit_once('-')?;
    let (name, ver) = rest.rsplit_once('-')?;
    if name.is_empty() || ver.is_empty() || rel.is_empty() {
        return None;
    }
    let version = &folder[name.len() + 1..];
    Some((name, version))
}

/// What pacman's database says: how many packages are installed and the
/// version (`pkgver-pkgrel`) of each of `wanted`, empty when not there.
pub fn packages(db: &Path, wanted: &[&str]) -> (u32, Vec<String>) {
    let mut count = 0u32;
    let mut found = vec![String::new(); wanted.len()];
    let Ok(dir) = std::fs::read_dir(db) else {
        return (0, found);
    };
    for e in dir.flatten() {
        if !e.file_type().is_ok_and(|t| t.is_dir()) {
            continue;
        }
        let folder = e.file_name().to_string_lossy().into_owned();
        let Some((name, version)) = package_of(&folder) else {
            continue;
        };
        count += 1;
        if let Some(i) = wanted.iter().position(|w| *w == name) {
            version.clone_into(&mut found[i]);
        }
    }
    (count, found)
}

/// A package version without its epoch and release, as people read it:
/// `1:0.52.1-2` → `0.52.1`.
pub fn plain_version(v: &str) -> String {
    let v = v.split_once(':').map_or(v, |(_, r)| r);
    v.rsplit_once('-').map_or(v, |(l, _)| l).to_owned()
}

/// The simurvan package's version (`0.1.0alpha1.r1234.gabcdef12-1`) as
/// the release (`0.1.0-alpha.1`) and the build (`r1234.gabcdef12`); the
/// inverse of the PKGBUILD's mapping. Empty parts when it is not that form.
pub fn simurvan_version(version: &str) -> (String, String) {
    let v = plain_version(version);
    let (release, build) = match v.split_once(".r") {
        Some((r, b))
            if b.split_once(".g").is_some_and(|(n, h)| {
                !n.is_empty()
                    && n.bytes().all(|c| c.is_ascii_digit())
                    && !h.is_empty()
                    && h.bytes().all(|c| c.is_ascii_hexdigit())
            }) =>
        {
            (r.to_owned(), format!("r{b}"))
        }
        _ => (v.clone(), String::new()),
    };
    // 0.1.0alpha1 → 0.1.0-alpha.1
    let mut parts = release.splitn(3, '.');
    let (Some(major), Some(minor), Some(rest)) = (parts.next(), parts.next(), parts.next()) else {
        return (String::new(), String::new());
    };
    let digits = rest.bytes().take_while(u8::is_ascii_digit).count();
    let (patch, pre) = rest.split_at(digits);
    let word = pre.trim_end_matches(|x: char| x.is_ascii_digit());
    let number = &pre[word.len()..];
    let ok = [major, minor, patch]
        .iter()
        .all(|x| !x.is_empty() && x.bytes().all(|d| d.is_ascii_digit()))
        && word.bytes().all(|d| d.is_ascii_lowercase())
        && (word.is_empty() == number.is_empty());
    if !ok {
        return (String::new(), String::new());
    }
    let release = if word.is_empty() {
        format!("{major}.{minor}.{patch}")
    } else {
        format!("{major}.{minor}.{patch}-{word}.{number}")
    };
    (release, build)
}

/// `%BUILDDATE%` of a package's `desc` in pacman's database.
pub fn build_date(desc: &str) -> u64 {
    let mut lines = desc.lines();
    while let Some(l) = lines.next() {
        if l.trim() == "%BUILDDATE%" {
            return lines
                .next()
                .and_then(|v| v.trim().parse().ok())
                .unwrap_or(0);
        }
    }
    0
}

/// `MemAvailable` from /proc/meminfo, in bytes.
pub fn memory_available(meminfo: &str) -> u64 {
    meminfo
        .lines()
        .find_map(|l| l.strip_prefix("MemAvailable:"))
        .and_then(|r| r.split_whitespace().next()?.parse::<u64>().ok())
        .map_or(0, |kib| kib * 1024)
}

/// When the last update that changed the system started (unix time): the
/// mark the last kept update left, or, on a system updated before that
/// mark was kept, the update journal (only an update that finished as
/// "updated", never one that was stopped or undone). The later wins.
pub fn last_update(mark: &str, journal: &str) -> u64 {
    let marked = mark.trim().parse::<u64>().unwrap_or(0);
    marked.max(journal_update(journal))
}

fn journal_update(journal: &str) -> u64 {
    match simurvan_system::journal::Entry::parse(journal) {
        Ok(e) => match &e.phase {
            simurvan_system::journal::Phase::Finished { result }
                if result.starts_with("updated") =>
            {
                e.started
            }
            _ => 0,
        },
        Err(_) => 0,
    }
}

/// The screens that are on, from `hyprctl -j monitors`.
pub fn screens(monitors_json: &str) -> Vec<AboutScreen> {
    let Ok(all) = serde_json::from_str::<Vec<crate::machine::HyprMonitor>>(monitors_json) else {
        return Vec::new();
    };
    all.into_iter()
        .filter(|m| !m.disabled && m.width > 0 && m.height > 0)
        .map(|m| {
            let title = format!("{} {}", m.make.trim(), m.model.trim())
                .trim()
                .to_owned();
            let inches = if m.physical_width > 0 && m.physical_height > 0 {
                let mm = f64::from(m.physical_width).hypot(f64::from(m.physical_height));
                (mm / 25.4 * 10.0).round() / 10.0
            } else {
                0.0
            };
            AboutScreen {
                builtin: builtin(&m.name),
                name: m.name,
                title,
                width: m.width,
                height: m.height,
                refresh: (m.refresh_rate * 100.0).round() / 100.0,
                scale: (m.scale * 100.0).round() / 100.0,
                inches,
            }
        })
        .collect()
}

/// The computer's own panel: `eDP-1`, `LVDS-1`, `DSI-1`.
pub fn builtin(connector: &str) -> bool {
    ["eDP", "LVDS", "DSI"].iter().any(|p| {
        connector
            .strip_prefix(p)
            .is_some_and(|r| r.is_empty() || r.starts_with('-'))
    })
}

/// "Intel Corporation" + "Alder Lake-P GT2 [Iris Xe Graphics]" → "Intel
/// Iris Xe Graphics": the vendor shortened, the marketing name when the
/// device names one in brackets; a virtio GPU by its own name.
pub fn gpu_name(vendor: &str, device: &str) -> String {
    let vendor = vendor
        .replace("Advanced Micro Devices, Inc. [AMD/ATI]", "AMD")
        .replace("NVIDIA Corporation", "NVIDIA")
        .replace("Intel Corporation", "Intel");
    let device = device
        .rsplit_once('[')
        .and_then(|(_, r)| r.strip_suffix(']'))
        .unwrap_or(device);
    // A virtio GPU is known by that name; the vendor before it says less.
    if device.trim_start().starts_with("Virtio") {
        return device.trim().to_owned();
    }
    format!("{} {}", vendor.trim(), device.trim())
        .trim()
        .to_owned()
}

/// A PCI slot without its domain when it is the first (`0000:00:02.0` →
/// `00:02.0`), as `lspci` writes it.
fn short_slot(slot: &str) -> &str {
    slot.strip_prefix("0000:").unwrap_or(slot)
}

/// `lspci -mm`: each display controller's slot and name.
pub fn lspci_gpus(lspci: &str) -> Vec<(String, String)> {
    lspci
        .lines()
        .filter_map(|l| {
            let f: Vec<&str> = l.split('"').collect();
            // slot "class" "vendor" "device" ...
            let (slot, class, vendor, device) = (f.first()?, f.get(1)?, f.get(3)?, f.get(5)?);
            let is_gpu =
                class.starts_with("VGA") || class.starts_with("3D") || class.starts_with("Display");
            is_gpu.then(|| (short_slot(slot.trim()).to_owned(), gpu_name(vendor, device)))
        })
        .collect()
}

/// The name the PCI ID list (`pci.ids`) gives `vendor:device` (hex).
pub fn pci_ids_name(pci_ids: &str, vendor: &str, device: &str) -> Option<String> {
    let (vendor, device) = (vendor.to_ascii_lowercase(), device.to_ascii_lowercase());
    let mut vname: Option<&str> = None;
    for l in pci_ids.lines() {
        if l.starts_with('#') || l.is_empty() {
            continue;
        }
        if let Some(rest) = l.strip_prefix('\t') {
            if rest.starts_with('\t') {
                continue;
            }
            let hit = vname
                .zip(rest.strip_prefix(device.as_str()))
                .filter(|(_, n)| n.starts_with("  "));
            if let Some((v, n)) = hit {
                return Some(gpu_name(v, n.trim()));
            }
        } else if vname.is_some() {
            // The next vendor: the device is not listed.
            return None;
        } else {
            vname = l
                .strip_prefix(vendor.as_str())
                .filter(|n| n.starts_with("  "))
                .map(str::trim);
        }
    }
    None
}

/// What the kernel's `uevent` file says: `KEY=value` lines.
fn uevent<'a>(text: &'a str, key: &str) -> &'a str {
    text.lines()
        .find_map(|l| l.strip_prefix(key).and_then(|r| r.strip_prefix('=')))
        .unwrap_or("")
        .trim()
}

fn read_trim(p: &Path) -> String {
    std::fs::read_to_string(p)
        .unwrap_or_default()
        .trim()
        .to_owned()
}

/// The firmware's framebuffer, before (or without) a real driver.
const FIRMWARE_FB: [&str; 3] = ["simple-framebuffer", "simpledrm", "efi-framebuffer"];

/// Every graphics card: the cards under `sys/class/drm` (each with the
/// screens plugged into it, whether it started the machine, its own memory
/// where the driver says it), then any display controller `lspci` lists
/// that no driver took. Named by `lspci` (`lspci_names`), else by the PCI
/// ID list (`pci_ids`, read only when needed), else by its vendor and
/// device number; the firmware's framebuffer is named as that, and left
/// out when a real card is there.
pub fn graphics(
    sys: &Path,
    lspci_names: &[(String, String)],
    pci_ids: &dyn Fn() -> String,
) -> Vec<AboutGpu> {
    let drm = sys.join("class/drm");
    let cards = crate::machine::gpus(sys);
    let connectors = crate::machine::entries(&drm);
    let mut out: Vec<(String, AboutGpu)> = Vec::new();
    // The firmware's framebuffer, kept apart: it is the picture of a card
    // no driver took, when `lspci` lists one.
    let mut fb: Vec<(String, AboutGpu)> = Vec::new();
    let mut ids: Option<String> = None;
    for g in &cards {
        let dev = drm.join(&g.card).join("device");
        let ev = std::fs::read_to_string(dev.join("uevent")).unwrap_or_default();
        let slot = short_slot(uevent(&ev, "PCI_SLOT_NAME")).to_owned();
        let firmware = FIRMWARE_FB.contains(&g.driver.as_str())
            || FIRMWARE_FB.contains(&uevent(&ev, "DRIVER"));
        if firmware && cards.len() > 1 {
            continue;
        }
        let (vid, did) = uevent(&ev, "PCI_ID").split_once(':').unwrap_or(("", ""));
        let name = if let Some((_, n)) = lspci_names
            .iter()
            .find(|(s, _)| !slot.is_empty() && *s == slot)
        {
            n.clone()
        } else if firmware {
            "Firmware framebuffer".to_owned()
        } else if !vid.is_empty() {
            let list = ids.get_or_insert_with(pci_ids);
            pci_ids_name(list, vid, did).unwrap_or_else(|| {
                format!("{} graphics {}", vendor_name(vid), did.to_ascii_lowercase())
                    .trim()
                    .to_owned()
            })
        } else {
            g.driver.clone()
        };
        if name.is_empty() {
            continue;
        }
        let prefix = format!("{}-", g.card);
        let screens = connectors
            .iter()
            .filter_map(|c| c.strip_prefix(&prefix))
            .filter(|c| read_trim(&drm.join(format!("{prefix}{c}")).join("status")) == "connected")
            .map(str::to_owned)
            .collect();
        let target = if firmware { &mut fb } else { &mut out };
        target.push((
            slot,
            AboutGpu {
                name,
                driver: g.driver.clone(),
                vram_bytes: read_trim(&dev.join("mem_info_vram_total"))
                    .parse()
                    .unwrap_or(0),
                boot: read_trim(&dev.join("boot_vga")) == "1",
                screens,
                software: g.software,
            },
        ));
    }
    let taken = out.len();
    for (slot, name) in lspci_names {
        if !out.iter().any(|(s, _)| s == slot) {
            out.push((
                slot.clone(),
                AboutGpu {
                    name: name.clone(),
                    ..AboutGpu::default()
                },
            ));
        }
    }
    // The framebuffer shows the screens of a card no driver took: one such
    // card takes its screens and is drawn on the processor; with none, the
    // framebuffer is all there is.
    match (out.len() - taken, fb.pop()) {
        (0, Some(f)) => out.push(f),
        (1, Some((_, f))) => {
            if let Some((_, g)) = out.last_mut() {
                g.screens = f.screens;
                g.software = true;
            }
        }
        _ => {}
    }
    out.into_iter().map(|(_, g)| g).collect()
}

/// A PCI vendor number as people know it, for a card the ID list does not
/// name; the number itself otherwise.
fn vendor_name(vid: &str) -> String {
    match vid.to_ascii_lowercase().as_str() {
        "8086" => "Intel".into(),
        "10de" => "NVIDIA".into(),
        "1002" => "AMD".into(),
        "1af4" => "Virtio".into(),
        "15ad" => "VMware".into(),
        "1234" => "QEMU".into(),
        v => format!("PCI vendor {v}"),
    }
}

/// /proc/cpuinfo: how many sockets (distinct `physical id`) and physical
/// cores (distinct `physical id` and `core id`); 0 when it does not say.
pub fn cpu_layout(cpuinfo: &str) -> (u32, u32) {
    let mut sockets = std::collections::BTreeSet::new();
    let mut cores = std::collections::BTreeSet::new();
    for block in cpuinfo.split("\n\n") {
        let get = |k: &str| {
            block.lines().find_map(|l| {
                let (a, b) = l.split_once(':')?;
                (a.trim() == k).then(|| b.trim().to_owned())
            })
        };
        let socket = get("physical id");
        if let Some(s) = &socket {
            sockets.insert(s.clone());
        }
        if let Some(c) = get("core id") {
            cores.insert((socket.unwrap_or_default(), c));
        }
    }
    let n = |x: usize| u32::try_from(x).unwrap_or(0);
    (n(sockets.len()), n(cores.len()))
}

/// The computer's own batteries under `sys/class/power_supply` (a mouse's
/// or a headset's battery has `scope` Device and is left out).
pub fn batteries(sys: &Path) -> Vec<AboutBattery> {
    let ps = sys.join("class/power_supply");
    crate::machine::entries(&ps)
        .into_iter()
        .filter_map(|name| {
            let d = ps.join(&name);
            let r = |f: &str| read_trim(&d.join(f));
            if r("type") != "Battery" || r("scope") == "Device" || r("present") == "0" {
                return None;
            }
            let num = |f: &str| r(f).parse::<u64>().ok().filter(|v| *v > 0);
            let health = num("energy_full")
                .zip(num("energy_full_design"))
                .or_else(|| num("charge_full").zip(num("charge_full_design")))
                .and_then(|(full, design)| u32::try_from((full * 100 + design / 2) / design).ok());
            let text = |f: &str| crate::system_panel::real_dmi(&r(f)).unwrap_or_default();
            Some(AboutBattery {
                maker: text("manufacturer"),
                model: text("model_name"),
                technology: text("technology"),
                health_percent: health,
                charge_percent: r("capacity").parse().ok().filter(|v| *v <= 100),
                cycles: num("cycle_count").and_then(|v| u32::try_from(v).ok()),
                status: text("status"),
                name,
            })
        })
        .collect()
}

/// The firmware's chassis type (SMBIOS): `laptop`, `desktop`, `tablet`,
/// `all-in-one`, `server`, or empty when it says nothing plain.
pub fn chassis(chassis_type: &str) -> String {
    match chassis_type.trim().parse::<u32>().unwrap_or(0) {
        3..=7 | 15 | 16 | 24 | 35 | 36 => "desktop",
        8 | 9 | 10 | 14 | 31 | 32 => "laptop",
        11 | 30 => "tablet",
        13 => "all-in-one",
        17 | 23 | 25 | 28 | 29 => "server",
        _ => "",
    }
    .into()
}

/// `systemd-detect-virt --vm`: the hypervisor's id (`kvm`), empty on a
/// real machine (it says `none`).
pub fn hypervisor(out: &str) -> String {
    let v = out.trim();
    if v == "none" {
        String::new()
    } else {
        v.to_owned()
    }
}

/// /proc/mounts: the other internal drives worth naming. Filesystems on a
/// block device other than the one `/` is on (a second subvolume of the
/// same drive is not another drive), not the boot partitions, not a
/// removable drive or one the desktop mounted for a person (`/run/media`).
pub fn drive_mounts(mounts: &str, sys: &Path) -> Vec<String> {
    let rows: Vec<(String, String)> = mounts
        .lines()
        .filter_map(|l| {
            let mut f = l.split_whitespace();
            let (src, target) = (f.next()?, f.next()?);
            Some((src.to_owned(), target.replace("\\040", " ")))
        })
        .collect();
    let root_src = rows
        .iter()
        .rev()
        .find(|(_, t)| t == "/")
        .map(|(s, _)| s.clone());
    let mut seen: Vec<String> = root_src.into_iter().collect();
    let mut out = Vec::new();
    for (src, target) in rows {
        let dev = src.strip_prefix("/dev/").unwrap_or("");
        let skip_target = target == "/"
            || [
                "/boot",
                "/efi",
                "/run/media",
                "/media",
                "/run/",
                "/var/lib/",
                "/snap",
                "/proc",
                "/sys",
                "/dev",
                "/tmp",
            ]
            .iter()
            .any(|p| target == *p || target.starts_with(&format!("{}/", p.trim_end_matches('/'))));
        if dev.is_empty()
            || dev.starts_with("loop")
            || dev.starts_with("zram")
            || skip_target
            || seen.contains(&src)
        {
            continue;
        }
        if removable(sys, dev) {
            continue;
        }
        seen.push(src);
        out.push(target);
    }
    out
}

/// The block device, the disk its partition is on, or (for a mapped
/// device: an unlocked or pooled drive) any device under it says it is
/// removable.
fn removable(sys: &Path, dev: &str) -> bool {
    let class = sys.join("class/block");
    let name = match dev.strip_prefix("mapper/") {
        // The kernel names a mapped device dm-N; its own name is in dm/name.
        Some(mapped) => crate::machine::entries(&class)
            .into_iter()
            .find(|e| e.starts_with("dm-") && read_trim(&class.join(e).join("dm/name")) == mapped),
        None => dev.rsplit('/').next().map(str::to_owned),
    };
    name.is_some_and(|n| removable_at(&class, &n, 0))
}

fn removable_at(class: &Path, name: &str, depth: u8) -> bool {
    let p = class.join(name);
    let at = |d: &Path| read_trim(&d.join("removable")) == "1";
    at(&p)
        || std::fs::canonicalize(&p)
            .ok()
            .and_then(|c| c.parent().map(Path::to_path_buf))
            .is_some_and(|d| at(&d))
        || (depth < 4
            && crate::machine::entries(&p.join("slaves"))
                .iter()
                .any(|s| removable_at(class, s, depth + 1)))
}

/// `df -B1 --output=target,size,avail -- MOUNTS`: each drive's size and
/// what is free (a mount point may hold spaces: the numbers are the last
/// two fields).
pub fn drives(df: &str) -> Vec<AboutDrive> {
    df.lines()
        .skip(1)
        .filter_map(|l| {
            let (rest, free) = l.trim_end().rsplit_once(char::is_whitespace)?;
            let (mount, total) = rest.trim_end().rsplit_once(char::is_whitespace)?;
            let (total, free) = (total.parse().ok()?, free.parse().ok()?);
            (total > 0).then(|| AboutDrive {
                mount: mount.trim().to_owned(),
                total_bytes: total,
                free_bytes: free,
            })
        })
        .collect()
}

/// When a file was last written (unix time), 0 when it is not there.
pub fn written_at(p: &Path) -> u64 {
    std::fs::metadata(p)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(std::time::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_channel_is_the_simurvan_repositorys() {
        let t = "[options]\nServer = https://x/download/stable\n\n[simurvan]\nSigLevel = Required\nServer = https://github.com/simurlabs/pkgs/releases/download/testing\nServer = https://codeberg.org/simurlabs/pkgs/releases/download/stable\n";
        assert_eq!(channel(t), "testing", "the first Server of [simurvan] only");
        let arm = "[simurvan]\nServer=https://github.com/simurlabs/pkgs/releases/download/stable-aarch64/\n";
        assert_eq!(channel(arm), "stable");
        assert_eq!(channel("[simurvan]\nServer = https://example/mine\n"), "");
        assert_eq!(channel("[core]\nServer = https://x/download/testing\n"), "");
        assert_eq!(channel(""), "");
    }

    #[test]
    fn package_folders_split_into_name_and_version() {
        assert_eq!(
            package_of("hyprland-0.52.1-1"),
            Some(("hyprland", "0.52.1-1"))
        );
        assert_eq!(
            package_of("xdg-desktop-portal-1.20.3-2"),
            Some(("xdg-desktop-portal", "1.20.3-2"))
        );
        assert_eq!(package_of("vim-2:9.1.0-1"), Some(("vim", "2:9.1.0-1")));
        assert_eq!(package_of("ALPM_DB_VERSION"), None);
        assert_eq!(package_of("a-1"), None);
        assert_eq!(plain_version("1:0.52.1-2"), "0.52.1");
        assert_eq!(plain_version("0.3.2-1"), "0.3.2");
    }

    #[test]
    fn the_simurvan_packages_version_reads_back_as_the_release_and_build() {
        assert_eq!(
            simurvan_version("0.1.0alpha1.r1234.gabcdef12-1"),
            ("0.1.0-alpha.1".into(), "r1234.gabcdef12".into())
        );
        assert_eq!(simurvan_version("1.2.0-3"), ("1.2.0".into(), String::new()));
        assert_eq!(
            simurvan_version("0.2.0rc10.r9.g0123abcd-1"),
            ("0.2.0-rc.10".into(), "r9.g0123abcd".into())
        );
        assert_eq!(simurvan_version("garbage"), (String::new(), String::new()));
        assert_eq!(
            simurvan_version("0.1.0alpha-1"),
            (String::new(), String::new())
        );
    }

    #[test]
    fn the_database_counts_packages_and_finds_versions() {
        let dir = tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}"));
        for f in [
            "hyprland-0.52.1-1",
            "quickshell-0.3.2-1",
            "simurvan-0.1.0alpha1.r5.g0123abcd-1",
            "linux-6.12.4.arch1-1",
        ] {
            std::fs::create_dir(dir.path().join(f)).unwrap_or_else(|e| unreachable!("{e}"));
        }
        std::fs::write(dir.path().join("ALPM_DB_VERSION"), "9\n")
            .unwrap_or_else(|e| unreachable!("{e}"));
        let (n, v) = packages(dir.path(), &["quickshell", "hyprland", "absent"]);
        assert_eq!(n, 4, "folders only; the version file is not a package");
        assert_eq!(v, vec!["0.3.2-1", "0.52.1-1", ""]);
        assert_eq!(
            packages(&dir.path().join("none"), &["x"]),
            (0, vec![String::new()])
        );
    }

    #[test]
    fn build_date_memory_and_the_last_update() {
        assert_eq!(
            build_date("%NAME%\nsimurvan\n\n%BUILDDATE%\n1765600000\n\n%INSTALLDATE%\n1\n"),
            1_765_600_000
        );
        assert_eq!(build_date("%NAME%\nx\n"), 0);
        assert_eq!(
            memory_available("MemTotal: 16 kB\nMemAvailable:   8 kB\n"),
            8 * 1024
        );
        assert_eq!(memory_available("MemTotal: 16 kB\n"), 0);
        let j = |phase: &str, result: &str| {
            format!("version=1\nstarted=1765000000\nphase={phase}\nresult={result}\n")
        };
        // The mark the last kept update left wins: an update after it that
        // changed nothing replaced the journal, not the date.
        assert_eq!(
            last_update("1764000000\n", &j("finished", "nothing changed")),
            1_764_000_000
        );
        assert_eq!(
            last_update("1764000000\n", &j("finished", "updated, snapshots 6..7")),
            1_765_000_000
        );
        // No mark (a system updated before the mark was kept): the journal.
        assert_eq!(
            last_update("", &j("finished", "updated, snapshots 4..5")),
            1_765_000_000
        );
        assert_eq!(last_update("", &j("finished", "nothing changed")), 0);
        assert_eq!(last_update("", &j("finished", "undone: x")), 0);
        assert_eq!(last_update("not a number", ""), 0);
        assert_eq!(last_update("", ""), 0);
    }

    #[test]
    fn only_screens_that_are_on() {
        let j = r#"[{"name":"eDP-1","make":"BOE","model":"0x0BCA","width":2256,"height":1504,"refreshRate":59.99900,"scale":1.5,"disabled":false},
                   {"name":"HDMI-A-1","make":"","model":"","width":0,"height":0,"refreshRate":0,"scale":1,"disabled":true}]"#;
        assert_eq!(
            screens(j),
            vec![AboutScreen {
                name: "eDP-1".into(),
                title: "BOE 0x0BCA".into(),
                width: 2256,
                height: 1504,
                refresh: 60.0,
                scale: 1.5,
                builtin: true,
                inches: 0.0,
            }]
        );
        assert_eq!(screens("not json"), Vec::<AboutScreen>::new());
    }

    /// A stand-in `sys` tree, written file by file.
    struct Sys(tempfile::TempDir);
    impl Sys {
        fn new() -> Self {
            Self(tempfile::tempdir().unwrap_or_else(|e| unreachable!("{e}")))
        }
        fn w(&self, p: &str, t: &str) -> &Self {
            let f = self.0.path().join(p);
            std::fs::create_dir_all(f.parent().unwrap_or(self.0.path()))
                .unwrap_or_else(|e| unreachable!("{e}"));
            std::fs::write(f, t).unwrap_or_else(|e| unreachable!("{e}"));
            self
        }
        fn link(&self, p: &str, to: &str) -> &Self {
            let f = self.0.path().join(p);
            std::fs::create_dir_all(f.parent().unwrap_or(self.0.path()))
                .unwrap_or_else(|e| unreachable!("{e}"));
            std::os::unix::fs::symlink(to, f).unwrap_or_else(|e| unreachable!("{e}"));
            self
        }
        /// A card under class/drm: its PCI device, its driver, its screens.
        fn card(
            &self,
            card: &str,
            slot: &str,
            id: &str,
            driver: &str,
            plugged: &[(&str, bool)],
        ) -> &Self {
            let dev = format!("class/drm/{card}/device");
            self.w(
                &format!("{dev}/uevent"),
                &format!("DRIVER={driver}\nPCI_ID={id}\nPCI_SLOT_NAME={slot}\n"),
            );
            self.w(
                &format!("{dev}/vendor"),
                &format!("0x{}\n", id[..4].to_ascii_lowercase()),
            );
            self.link(
                &format!("{dev}/driver"),
                &format!("/bus/pci/drivers/{driver}"),
            );
            for (c, on) in plugged {
                self.w(
                    &format!("class/drm/{card}-{c}/status"),
                    if *on { "connected\n" } else { "disconnected\n" },
                );
            }
            self
        }
        fn path(&self) -> &Path {
            self.0.path()
        }
    }

    const LSPCI_HYBRID: &str = "00:02.0 \"VGA compatible controller\" \"Intel Corporation\" \"Alder Lake-P GT2 [Iris Xe Graphics]\" -r0c \"Lenovo\" \"Device 22e4\"\n\
        01:00.0 \"3D controller\" \"NVIDIA Corporation\" \"GA107M [GeForce RTX 3050 Mobile]\" -ra1 \"Lenovo\" \"Device 22e4\"\n\
        00:1f.3 \"Audio device\" \"Intel Corporation\" \"Alder Lake PCH-P High Definition Audio Controller\" -r01 \"Lenovo\" \"Device 22e4\"\n";

    fn no_ids() -> String {
        String::new()
    }

    #[test]
    fn no_graphics_card_says_none() {
        let sys = Sys::new();
        assert!(
            graphics(sys.path(), &[], &no_ids).is_empty(),
            "nothing made up"
        );
    }

    #[test]
    fn one_card_drives_the_built_in_screen() {
        let sys = Sys::new();
        sys.card(
            "card1",
            "0000:00:02.0",
            "8086:46A6",
            "i915",
            &[("eDP-1", true), ("HDMI-A-1", false)],
        )
        .w("class/drm/card1/device/boot_vga", "1\n");
        let g = graphics(sys.path(), &lspci_gpus(LSPCI_HYBRID)[..1], &no_ids);
        assert_eq!(g.len(), 1);
        assert_eq!(g[0].name, "Intel Iris Xe Graphics");
        assert_eq!(g[0].driver, "i915");
        assert!(g[0].boot && !g[0].software);
        assert_eq!(
            g[0].screens,
            vec!["eDP-1".to_owned()],
            "only what is plugged in"
        );
        assert_eq!(g[0].vram_bytes, 0, "i915 says no own memory: none shown");
    }

    #[test]
    fn a_hybrid_laptop_has_two_cards_and_the_screens_are_marked() {
        let sys = Sys::new();
        sys.card(
            "card0",
            "0000:01:00.0",
            "10DE:25A2",
            "nvidia",
            &[("DP-1", true)],
        )
        .card(
            "card1",
            "0000:00:02.0",
            "8086:46A6",
            "i915",
            &[("eDP-1", true)],
        )
        .w("class/drm/card1/device/boot_vga", "1\n")
        .w("class/drm/card0/device/boot_vga", "0\n");
        let g = graphics(sys.path(), &lspci_gpus(LSPCI_HYBRID), &no_ids);
        assert_eq!(
            g.iter()
                .map(|x| (x.name.as_str(), x.screens.join(","), x.boot))
                .collect::<Vec<_>>(),
            vec![
                ("NVIDIA GeForce RTX 3050 Mobile", "DP-1".into(), false),
                ("Intel Iris Xe Graphics", "eDP-1".into(), true)
            ]
        );
    }

    #[test]
    fn three_cards_with_own_memory_and_one_no_driver_took() {
        let sys = Sys::new();
        sys.card(
            "card0",
            "0000:03:00.0",
            "1002:73BF",
            "amdgpu",
            &[("DP-1", true), ("DP-2", true)],
        )
        .w(
            "class/drm/card0/device/mem_info_vram_total",
            "17163091968\n",
        )
        .card("card1", "0000:00:02.0", "8086:4680", "i915", &[]);
        let lspci = "00:02.0 \"VGA compatible controller\" \"Intel Corporation\" \"AlderLake-S GT1 [UHD Graphics 770]\"\n\
            03:00.0 \"VGA compatible controller\" \"Advanced Micro Devices, Inc. [AMD/ATI]\" \"Navi 21 [Radeon RX 6800/6800 XT / 6900 XT]\"\n\
            05:00.0 \"VGA compatible controller\" \"NVIDIA Corporation\" \"TU117 [GeForce GTX 1650]\"\n";
        let g = graphics(sys.path(), &lspci_gpus(lspci), &no_ids);
        assert_eq!(g.len(), 3);
        assert_eq!(g[0].name, "AMD Radeon RX 6800/6800 XT / 6900 XT");
        assert_eq!(g[0].vram_bytes, 17_163_091_968);
        assert_eq!(g[0].screens, vec!["DP-1".to_owned(), "DP-2".to_owned()]);
        assert_eq!(g[1].screens, Vec::<String>::new(), "no screen on it");
        assert_eq!(
            (g[2].name.as_str(), g[2].driver.as_str()),
            ("NVIDIA GeForce GTX 1650", ""),
            "listed, no driver took it"
        );
    }

    #[test]
    fn without_lspci_the_pci_id_list_names_the_card_else_its_numbers() {
        let sys = Sys::new();
        sys.card(
            "card0",
            "0000:00:01.0",
            "1AF4:1050",
            "virtio-pci",
            &[("Virtual-1", true)],
        );
        let ids = || {
            "# comment\n8086  Intel Corporation\n\t46a6  Alder Lake-P GT2 [Iris Xe Graphics]\n1af4  Virtio stand-in vendor\n\t1050  Virtio 1.0 GPU\n\t\t1af4 1100  QEMU subsystem\n".to_owned()
        };
        let g = graphics(sys.path(), &[], &ids);
        assert_eq!(g[0].name, "Virtio 1.0 GPU", "known by its own name");
        assert!(g[0].software, "no virgl: drawn on the processor");
        let g = graphics(sys.path(), &[], &no_ids);
        assert_eq!(
            g[0].name, "Virtio graphics 1050",
            "its own numbers, never a made-up model"
        );
        assert_eq!(
            pci_ids_name(&ids(), "8086", "46A6").as_deref(),
            Some("Intel Iris Xe Graphics")
        );
        assert_eq!(pci_ids_name(&ids(), "8086", "ffff"), None);
    }

    #[test]
    fn a_virtual_machine_shows_its_virtual_adapter_honestly() {
        let sys = Sys::new();
        sys.card(
            "card0",
            "0000:00:0f.0",
            "15AD:0405",
            "vmwgfx",
            &[("Virtual-1", true)],
        );
        let lspci = "00:0f.0 \"VGA compatible controller\" \"VMware\" \"SVGA II Adapter\"\n";
        let g = graphics(sys.path(), &lspci_gpus(lspci), &no_ids);
        assert_eq!(g[0].name, "VMware SVGA II Adapter");
        assert_eq!(hypervisor("vmware\n"), "vmware");
        assert_eq!(hypervisor("none\n"), "", "a real machine");
    }

    #[test]
    fn the_firmware_framebuffer_only_when_it_is_all_there_is() {
        let sys = Sys::new();
        sys.w(
            "class/drm/card0/device/uevent",
            "DRIVER=simple-framebuffer\n",
        )
        .link(
            "class/drm/card0/device/driver",
            "/bus/platform/drivers/simple-framebuffer",
        )
        .w("class/drm/card0-Unknown-1/status", "connected\n");
        let g = graphics(sys.path(), &[], &no_ids);
        assert_eq!(g[0].name, "Firmware framebuffer");
        assert!(g[0].software);
        sys.card(
            "card1",
            "0000:00:02.0",
            "8086:46A6",
            "i915",
            &[("eDP-1", true)],
        );
        let g = graphics(sys.path(), &lspci_gpus(LSPCI_HYBRID)[..1], &no_ids);
        assert_eq!(
            g.len(),
            1,
            "a real card is there: the framebuffer is the same hardware"
        );
    }

    #[test]
    fn one_two_and_three_screens() {
        let one = r#"[{"name":"eDP-1","make":"BOE","model":"NE135","width":2880,"height":1920,"refreshRate":120,"scale":2,"physicalWidth":290,"physicalHeight":190}]"#;
        let two = r#"[{"name":"eDP-1","make":"BOE","model":"NE135","width":2880,"height":1920,"refreshRate":120,"scale":2},
                      {"name":"DP-1","make":"Dell Inc.","model":"DELL U2723QE","width":3840,"height":2160,"refreshRate":59.997,"scale":1.5,"physicalWidth":600,"physicalHeight":340}]"#;
        let three = r#"[{"name":"DP-1","make":"","model":"","width":2560,"height":1440,"refreshRate":144,"scale":1},
                        {"name":"DP-2","make":"","model":"","width":2560,"height":1440,"refreshRate":144,"scale":1},
                        {"name":"HDMI-A-1","make":"","model":"","width":1920,"height":1080,"refreshRate":60,"scale":1}]"#;
        let s1 = screens(one);
        assert_eq!(s1.len(), 1);
        assert!(s1[0].builtin);
        assert!((s1[0].inches - 13.6).abs() < 0.05, "{}", s1[0].inches);
        let s2 = screens(two);
        assert_eq!(
            s2.iter()
                .map(|s| (s.name.as_str(), s.builtin))
                .collect::<Vec<_>>(),
            vec![("eDP-1", true), ("DP-1", false)]
        );
        assert!(
            (s2[1].inches - 27.2).abs() < 0.05 && s2[0].inches == 0.0,
            "no size reported: none shown"
        );
        let s3 = screens(three);
        assert_eq!(s3.len(), 3);
        assert!(s3.iter().all(|s| !s.builtin && s.title.is_empty()));
        assert!(builtin("LVDS-1") && builtin("DSI-1") && !builtin("DP-1") && !builtin("eDPx"));
    }

    #[test]
    fn sockets_cores_and_threads() {
        let block =
            |p: u32, c: u32| format!("processor\t: 0\nphysical id\t: {p}\ncore id\t\t: {c}\n");
        let laptop = (0..4)
            .map(|c| block(0, c))
            .chain((0..4).map(|c| block(0, c)))
            .collect::<Vec<_>>()
            .join("\n");
        assert_eq!(cpu_layout(&laptop), (1, 4), "eight threads on four cores");
        let server = (0..2)
            .flat_map(|p| (0..8).map(move |c| block(p, c)))
            .collect::<Vec<_>>()
            .join("\n");
        assert_eq!(cpu_layout(&server), (2, 16), "two sockets of eight cores");
        assert_eq!(
            cpu_layout("processor : 0\nBogoMIPS : 48.00\n\nprocessor : 1\n"),
            (0, 0),
            "an Arm board says neither"
        );
    }

    #[test]
    fn a_laptops_battery_and_a_desktop_without_one() {
        let sys = Sys::new();
        assert!(
            batteries(sys.path()).is_empty(),
            "a desktop: no battery row"
        );
        sys.w("class/power_supply/AC/type", "Mains\n")
            .w("class/power_supply/hidpp_battery_0/type", "Battery\n")
            .w("class/power_supply/hidpp_battery_0/scope", "Device\n")
            .w("class/power_supply/BAT0/type", "Battery\n")
            .w("class/power_supply/BAT0/energy_full", "49180000\n")
            .w("class/power_supply/BAT0/energy_full_design", "57000000\n")
            .w("class/power_supply/BAT0/capacity", "76\n")
            .w("class/power_supply/BAT0/cycle_count", "0\n")
            .w("class/power_supply/BAT0/status", "Discharging\n")
            .w("class/power_supply/BAT0/manufacturer", "SMP\n")
            .w("class/power_supply/BAT0/model_name", "5B10W13975\n")
            .w("class/power_supply/BAT0/technology", "Li-poly\n");
        let b = batteries(sys.path());
        assert_eq!(b.len(), 1, "the mouse's battery is not the computer's");
        assert_eq!(b[0].name, "BAT0");
        assert_eq!(b[0].health_percent, Some(86));
        assert_eq!(b[0].charge_percent, Some(76));
        assert_eq!(b[0].cycles, None, "0 cycles means it does not count them");
        assert_eq!(
            (
                b[0].maker.as_str(),
                b[0].model.as_str(),
                b[0].status.as_str()
            ),
            ("SMP", "5B10W13975", "Discharging")
        );
        sys.w("class/power_supply/BAT1/type", "Battery\n")
            .w("class/power_supply/BAT1/charge_full", "3000000\n")
            .w("class/power_supply/BAT1/charge_full_design", "4000000\n")
            .w("class/power_supply/BAT1/cycle_count", "212\n");
        let b = batteries(sys.path());
        assert_eq!(b.len(), 2, "two batteries, both listed");
        assert_eq!(
            (b[1].health_percent, b[1].cycles, b[1].charge_percent),
            (Some(75), Some(212), None)
        );
    }

    #[test]
    fn the_kind_of_computer() {
        assert_eq!(chassis("10\n"), "laptop");
        assert_eq!(chassis("3"), "desktop");
        assert_eq!(chassis("13"), "all-in-one");
        assert_eq!(chassis("1"), "", "Other says nothing");
        assert_eq!(chassis(""), "");
    }

    #[test]
    fn other_internal_drives() {
        let sys = Sys::new();
        sys.w("block/sdb/removable", "1\n")
            .w("block/sdb/sdb1/size", "1\n")
            .link("class/block/sdb1", "../../block/sdb/sdb1")
            .w("block/nvme1n1/removable", "0\n")
            .w("block/nvme1n1/nvme1n1p1/size", "1\n")
            .link("class/block/nvme1n1p1", "../../block/nvme1n1/nvme1n1p1");
        let mounts = "/dev/nvme0n1p2 / btrfs rw 0 0\nproc /proc proc rw 0 0\n/dev/nvme0n1p2 /home btrfs rw 0 0\n\
            /dev/nvme0n1p1 /boot vfat rw 0 0\n/dev/nvme1n1p1 /mnt/Big\\040Data ext4 rw 0 0\n/dev/sdb1 /mnt/stick vfat rw 0 0\n\
            /dev/sdc1 /run/media/saman/USB vfat rw 0 0\n/dev/loop0 /var/lib/x squashfs ro 0 0\ntmpfs /tmp tmpfs rw 0 0\n";
        assert_eq!(
            drive_mounts(mounts, sys.path()),
            vec!["/mnt/Big Data".to_owned()]
        );
        assert!(
            drive_mounts("/dev/sda2 / ext4 rw 0 0\n", sys.path()).is_empty(),
            "one drive: no list"
        );
        let df = "Mounted on         1B-blocks          Avail\n/mnt/Big Data 1000204886016 225485783040\n/x 0 0\n";
        assert_eq!(
            drives(df),
            vec![AboutDrive {
                mount: "/mnt/Big Data".into(),
                total_bytes: 1_000_204_886_016,
                free_bytes: 225_485_783_040
            }]
        );
    }

    #[test]
    fn a_driver_that_failed_leaves_one_card_not_two() {
        let sys = Sys::new();
        sys.w(
            "class/drm/card0/device/uevent",
            "DRIVER=simple-framebuffer\n",
        )
        .link(
            "class/drm/card0/device/driver",
            "/bus/platform/drivers/simple-framebuffer",
        )
        .w("class/drm/card0-Unknown-1/status", "connected\n");
        let lspci = "01:00.0 \"VGA compatible controller\" \"NVIDIA Corporation\" \"AD106 [GeForce RTX 4060 Ti]\"\n";
        let g = graphics(sys.path(), &lspci_gpus(lspci), &no_ids);
        assert_eq!(g.len(), 1, "the framebuffer is that card's picture: {g:?}");
        assert_eq!(g[0].name, "NVIDIA GeForce RTX 4060 Ti");
        assert_eq!(g[0].driver, "", "no driver took it");
        assert!(g[0].software, "and it is drawn on the processor");
        assert_eq!(g[0].screens, vec!["Unknown-1".to_owned()]);
    }

    #[test]
    fn an_unlocked_removable_drive_is_not_internal() {
        let sys = Sys::new();
        sys.w("block/sdb/removable", "1\n")
            .w("block/sdb/sdb1/size", "1\n")
            .link("class/block/sdb1", "../../block/sdb/sdb1")
            .w("block/dm-0/dm/name", "backup\n")
            .w("block/dm-0/slaves/sdb1/.keep", "")
            .link("class/block/dm-0", "../../block/dm-0")
            .w("block/nvme0n1/removable", "0\n")
            .w("block/nvme0n1/nvme0n1p3/size", "1\n")
            .link("class/block/nvme0n1p3", "../../block/nvme0n1/nvme0n1p3")
            .w("block/dm-1/dm/name", "vg-data\n")
            .w("block/dm-1/slaves/nvme0n1p3/.keep", "")
            .link("class/block/dm-1", "../../block/dm-1");
        let mounts = "/dev/nvme0n1p2 / ext4 rw 0 0\n/dev/mapper/backup /mnt/backup ext4 rw 0 0\n/dev/mapper/vg-data /data ext4 rw 0 0\n";
        assert_eq!(
            drive_mounts(mounts, sys.path()),
            vec!["/data".to_owned()],
            "the mapped removable drive is followed to its stick"
        );
    }
}
