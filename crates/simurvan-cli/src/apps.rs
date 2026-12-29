//! The Simurvan menu's Install section (ADR 0234): apps a person may add
//! or remove with one tap, each a few packages from Arch's repositories.
//!
//! The list is `/usr/share/simurvan/apps.json` (the copy this program was
//! built with when that is missing). `simurvan apps --json` gives it to the
//! shell with what is installed and how much each would take;
//! `simurvan apps add ID...` installs through `simurvan update --add` (its
//! lock, snapshot pair, health check and undo); `simurvan apps remove
//! ID...` takes the packages out again, never one the base set (ADR 0222)
//! or another installed app still uses.
use crate::vendor;
use serde::{Deserialize, Serialize};
use simurvan_system::baseline;
use simurvan_system::{Arch, Exec, Machine, update};
use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::path::Path;
use std::process::{Command, ExitCode};

/// The list as this program was built with it.
pub const CATALOG: &str = include_str!("../../../system/usr/share/simurvan/apps.json");
/// Where the simurvan package ships it.
pub const SHIPPED: &str = "/usr/share/simurvan/apps.json";

/// Podman's `docker` command: Docker's own replaces it (ADR 0234).
const PODMAN_DOCKER: &str = "podman-docker";

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Section {
    pub id: String,
    pub title: String,
    pub icon: String,
    /// Shown after a gap below the sections before it (Games, ADR 0365).
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub apart: bool,
    /// Its tabs, each app in one (AI: Terminal and Apps, ADR 0366).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub tabs: Vec<Tab>,
}

/// A tab of a section: the agents for the terminal, the desktop apps.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Tab {
    pub id: String,
    pub title: String,
    pub icon: String,
}

#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct App {
    pub id: String,
    pub title: String,
    /// Its one-colour mark on the page (ADR 0365): "mark:<slug>" (Simple
    /// Icons), "symbolic:<app>" (the app's own symbolic icon),
    /// "glyph:<name>" (drawn for Simurvan), each a path in the shell's
    /// Marks.js, or "letters:<text>" (one to three) as the last resort.
    pub icon: String,
    /// The small head it sits under in its section (Launchers), if any.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub group: String,
    pub section: String,
    pub about: String,
    /// What it needs beside its packages: "drivers32", the 32-bit
    /// graphics drivers of the machine's own (see `drivers32`).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub needs: Vec<String>,
    /// The machines it is offered on, by pacman's arch name; none named,
    /// every one. An app that runs 32-bit programs is for `x86_64` only:
    /// aarch64 has no [multilib] (ADR 0240 decision 3, ADR 0365).
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub arch: Vec<String>,
    /// The tab of its section it sits in, where the section has tabs.
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub tab: String,
    /// Arch's packages; for a vendor app, what its file needs beside it.
    #[serde(default)]
    pub packages: Vec<String>,
    /// The vendor lane's recipe (ADR 0366): the vendor's own file, pinned
    /// by SHA-256, downloaded and made a package on the machine.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub vendor: Option<vendor::Vendor>,
}

impl App {
    /// Whether this app installs on a machine of `arch`.
    pub fn offered_on(&self, arch: Arch) -> bool {
        (self.arch.is_empty() || self.arch.iter().any(|a| a == arch.name()))
            && self.vendor.as_ref().is_none_or(|v| v.file(arch).is_some())
    }

    /// Every package it is on the machine: its packages and, for a vendor
    /// app, the package its file became.
    pub fn owned(&self) -> Vec<String> {
        let mut all = self.packages.clone();
        if self.vendor.is_some() {
            all.push(vendor::package_name(&self.id));
        }
        all
    }

    /// Whether it takes a [multilib] package: a need (drivers32, vulkan32),
    /// or a lib32 package.
    fn runs_32_bit(&self) -> bool {
        !self.needs.is_empty() || self.packages.iter().any(|p| p.starts_with("lib32-"))
    }
}

/// The one need there is: the 32-bit graphics drivers a 32-bit game, or
/// a program run through Wine or Proton, draws with.
pub const DRIVERS32: &str = "drivers32";
/// The other: the machine's own 32-bit Vulkan driver, for a package that
/// needs lib32-vulkan-driver (Steam). It is there already or added with
/// drivers32; where neither, adding is refused, so pacman never picks a
/// provider of lib32-vulkan-driver (ADR 0365).
pub const VULKAN32: &str = "vulkan32";

/// The 32-bit Vulkan drivers a machine may have as its own.
fn is_vulkan32(p: &str) -> bool {
    p == "lib32-nvidia-utils" || (p.starts_with("lib32-vulkan-") && p != "lib32-vulkan-icd-loader")
}

/// Why `app`, needing vulkan32, cannot be added where `have` is installed
/// and `adding` comes with it; None when it can.
fn vulkan32_refusal(app: &App, have: &BTreeSet<String>, adding: &[String]) -> Option<String> {
    if !app.needs.iter().any(|n| n == VULKAN32) || have.iter().chain(adding).any(|p| is_vulkan32(p))
    {
        return None;
    }
    Some(if have.contains("nvidia-580xx-utils") {
        format!(
            "{} needs a 32-bit Vulkan driver, and the NVIDIA 580 driver has no 32-bit part in Simurvan yet",
            app.title
        )
    } else {
        format!(
            "{} needs a 32-bit Vulkan driver, and this machine has no Vulkan driver of its own with a 32-bit part",
            app.title
        )
    })
}

/// Each 64-bit driver a machine may have, its 32-bit counterpart, and the
/// graphics it is for as the page names them ("" for Mesa's OpenGL, which
/// every one uses). The machine's own drivers decide, set at install by
/// the hardware table: nothing is probed again, and pacman is never left
/// to choose a provider of lib32-vulkan-driver.
const DRIVER_PAIRS: [(&str, &str, &str); 4] = [
    ("mesa", "lib32-mesa", ""),
    ("vulkan-radeon", "lib32-vulkan-radeon", "AMD Radeon"),
    ("vulkan-intel", "lib32-vulkan-intel", "Intel graphics"),
    ("nvidia-utils", "lib32-nvidia-utils", "NVIDIA"),
];

/// The 32-bit drivers a game would add on this machine, and the graphics
/// they are for; both empty when every one is there.
#[derive(Debug, Default, Serialize, PartialEq, Eq)]
pub struct Drivers32 {
    pub packages: Vec<String>,
    pub graphics: Vec<String>,
}

/// The 32-bit drivers for the page: those of `drivers32` when one of the
/// apps offered needs them, else none (an aarch64 machine has no game that
/// does, ADR 0365).
pub fn drivers32_for(offered: &[&App], have: &BTreeSet<String>) -> Drivers32 {
    if offered
        .iter()
        .any(|a| a.needs.iter().any(|n| n == DRIVERS32))
    {
        drivers32(have)
    } else {
        Drivers32::default()
    }
}

pub fn drivers32(have: &BTreeSet<String>) -> Drivers32 {
    let mut d = Drivers32::default();
    for (own, lib32, name) in DRIVER_PAIRS {
        if have.contains(own) && !have.contains(lib32) {
            d.packages.push(lib32.to_owned());
            if !name.is_empty() {
                d.graphics.push(name.to_owned());
            }
        }
    }
    d
}

/// An apps.json icon the page can draw (ADR 0365).
fn valid_icon(icon: &str) -> bool {
    match icon.split_once(':') {
        Some(("mark" | "symbolic" | "glyph", name)) => {
            !name.is_empty()
                && name
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        }
        Some(("letters", text)) => (1..=3).contains(&text.chars().count()),
        _ => false,
    }
}

#[derive(Debug, Clone, Deserialize)]
pub struct Catalog {
    pub sections: Vec<Section>,
    pub apps: Vec<App>,
}

fn valid_name(p: &str) -> bool {
    !p.is_empty()
        && !p.starts_with('-')
        && p.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "@._+-".contains(c))
}

/// The base set every machine of `arch` has (ADR 0222, ADR 0233).
fn base_set(arch: Arch) -> BTreeSet<String> {
    baseline::package_list(arch, baseline::BASE_TXT)
        .into_iter()
        .collect()
}

impl Catalog {
    /// Read and check `text`: ids once each, every app in a section that
    /// exists, package names pacman takes, and none of the base set (an
    /// app's Remove must never take a package every machine has).
    pub fn parse(text: &str) -> Result<Self, String> {
        let c: Self = serde_json::from_str(text).map_err(|e| format!("apps.json: {e}"))?;
        let sections: BTreeSet<&str> = c.sections.iter().map(|s| s.id.as_str()).collect();
        if sections.len() != c.sections.len() {
            return Err("apps.json: a section id is there twice".into());
        }
        let base = base_set(Arch::X86_64);
        let mut ids = BTreeSet::new();
        for a in &c.apps {
            if !ids.insert(a.id.as_str()) {
                return Err(format!("apps.json: {} is there twice", a.id));
            }
            if !sections.contains(a.section.as_str()) {
                return Err(format!(
                    "apps.json: {} is in no section ({})",
                    a.id, a.section
                ));
            }
            if !valid_icon(&a.icon) {
                return Err(format!("apps.json: {}: \"{}\" is no icon", a.id, a.icon));
            }
            if let Some(n) = a.needs.iter().find(|n| *n != DRIVERS32 && *n != VULKAN32) {
                return Err(format!("apps.json: {}: \"{n}\" is no need", a.id));
            }
            if let Some(x) = a
                .arch
                .iter()
                .find(|x| ![Arch::X86_64, Arch::Aarch64].iter().any(|m| m.name() == *x))
            {
                return Err(format!(
                    "apps.json: {}: \"{x}\" is no arch Simurvan is built for",
                    a.id
                ));
            }
            if a.runs_32_bit() && a.arch != [Arch::X86_64.name()] {
                return Err(format!(
                    "apps.json: {} runs 32-bit programs, so it is for x86_64 only (\"arch\": [\"x86_64\"])",
                    a.id
                ));
            }
            let sec = c.sections.iter().find(|s| s.id == a.section);
            match sec {
                Some(s) if !s.tabs.is_empty() => {
                    if !s.tabs.iter().any(|t| t.id == a.tab) {
                        return Err(format!(
                            "apps.json: {} is in no tab of {} (\"{}\")",
                            a.id, s.id, a.tab
                        ));
                    }
                }
                _ if !a.tab.is_empty() => {
                    return Err(format!("apps.json: {}: {} has no tabs", a.id, a.section));
                }
                _ => {}
            }
            if let Some(v) = &a.vendor {
                v.check(&a.id)?;
                if let Some(p) = v.depends.iter().find(|p| !valid_name(p)) {
                    return Err(format!("apps.json: {}: \"{p}\" is no package name", a.id));
                }
                if a.runs_32_bit() {
                    return Err(format!(
                        "apps.json: {}: a vendor app runs no 32-bit programs",
                        a.id
                    ));
                }
            } else if a.packages.is_empty() {
                return Err(format!("apps.json: {} has no packages", a.id));
            }
            for p in &a.packages {
                if !valid_name(p) {
                    return Err(format!("apps.json: {}: \"{p}\" is no package name", a.id));
                }
                if base.contains(p) {
                    return Err(format!(
                        "apps.json: {}: {p} is in the base set every machine has",
                        a.id
                    ));
                }
            }
        }
        Ok(c)
    }

    /// The shipped list, else the one built in.
    pub fn load() -> Result<Self, String> {
        let text = std::fs::read_to_string(SHIPPED).unwrap_or_else(|_| CATALOG.to_owned());
        Self::parse(&text)
    }

    /// The apps a machine of `arch` is offered, in the list's order.
    pub fn offered(&self, arch: Arch) -> Vec<&App> {
        self.apps.iter().filter(|a| a.offered_on(arch)).collect()
    }

    fn find(&self, id: &str) -> Result<&App, String> {
        self.apps
            .iter()
            .find(|a| a.id == id)
            .ok_or_else(|| format!("no app \"{id}\" (simurvan apps lists them)"))
    }
}

/// An app is installed when every one of its packages is.
pub fn is_installed(app: &App, have: &BTreeSet<String>) -> bool {
    app.owned().iter().all(|p| have.contains(p))
}

/// What `add` does: packages to take out first (Podman's `docker` when
/// Docker comes), the packages to install, and whether Docker is set up
/// after.
#[derive(Debug, PartialEq, Eq)]
pub struct AddPlan {
    pub remove_first: Vec<String>,
    pub install: Vec<String>,
    pub docker: bool,
    /// Vendor apps to make from their vendor's file after `install`
    /// (ADR 0366), by id.
    pub vendor: Vec<String>,
}

pub fn plan_add(
    c: &Catalog,
    ids: &[String],
    have: &BTreeSet<String>,
    arch: Arch,
) -> Result<AddPlan, String> {
    let mut install = Vec::new();
    let mut docker = false;
    // The 32-bit drivers first, once, when one of the apps needs them
    // (ADR 0365): the game's own packages then find them there.
    let mut wanted = Vec::new();
    for id in ids {
        let a = c.find(id)?;
        if !a.offered_on(arch) {
            return Err(format!(
                "{id} is not offered on {}: it installs on {} only",
                arch.name(),
                a.arch.join(", ")
            ));
        }
        wanted.push(a);
    }
    if wanted
        .iter()
        .any(|a| a.needs.iter().any(|n| n == DRIVERS32))
    {
        install.extend(drivers32(have).packages);
    }
    for a in &wanted {
        if let Some(why) = vulkan32_refusal(a, have, &install) {
            return Err(why);
        }
    }
    let mut from_vendor = Vec::new();
    for a in wanted {
        if a.vendor.is_some()
            && !have.contains(&vendor::package_name(&a.id))
            && !from_vendor.contains(&a.id)
        {
            from_vendor.push(a.id.clone());
        }
        docker |= a.packages.iter().any(|p| p == "docker");
        for p in &a.packages {
            if !have.contains(p) && !install.contains(p) {
                install.push(p.clone());
            }
        }
    }
    let remove_first = if docker && have.contains(PODMAN_DOCKER) && !have.contains("docker") {
        vec![PODMAN_DOCKER.to_owned()]
    } else {
        Vec::new()
    };
    Ok(AddPlan {
        remove_first,
        install,
        docker,
        vendor: from_vendor,
    })
}

/// The vendor apps of `ids` whose made package is installed at another
/// version than their recipe pins (`installed`: package name to pacman
/// version): adding one again makes the pinned version over it (ADR 0366).
pub fn stale_vendor(
    c: &Catalog,
    ids: &[String],
    installed: &BTreeMap<String, String>,
) -> Vec<String> {
    let mut out = Vec::new();
    for id in ids {
        let Ok(a) = c.find(id) else { continue };
        let Some(v) = &a.vendor else { continue };
        let Some(have) = installed.get(&vendor::package_name(&a.id)) else {
            continue;
        };
        if *have != format!("{}-1", v.version) && !out.contains(&a.id) {
            out.push(a.id.clone());
        }
    }
    out
}

/// The vendor apps of `ids` to make now (`installed`: package name to
/// pacman version, read under the update lock): those whose made package
/// is missing or not at the recipe's pin. One whose pin is installed is
/// left as it is (ADR 0366).
pub fn vendor_to_make(
    c: &Catalog,
    ids: &[String],
    installed: &BTreeMap<String, String>,
) -> Vec<String> {
    let mut out = Vec::new();
    for id in ids {
        let Ok(a) = c.find(id) else { continue };
        let Some(v) = &a.vendor else { continue };
        let pinned = format!("{}-1", v.version);
        if installed.get(&vendor::package_name(&a.id)) != Some(&pinned) && !out.contains(&a.id) {
            out.push(a.id.clone());
        }
    }
    out
}

/// What `remove` takes out: the installed packages of `ids`, less those an
/// installed app not being removed also has, and never one of the base
/// set.
pub fn plan_remove(
    c: &Catalog,
    ids: &[String],
    have: &BTreeSet<String>,
    base: &BTreeSet<String>,
) -> Result<Vec<String>, String> {
    let mut gone = Vec::new();
    for id in ids {
        c.find(id)?;
    }
    let kept: BTreeSet<String> = c
        .apps
        .iter()
        .filter(|a| !ids.contains(&a.id) && is_installed(a, have))
        .flat_map(App::owned)
        .collect();
    for id in ids {
        for p in &c.find(id)?.owned() {
            if have.contains(p) && !kept.contains(p) && !base.contains(p) && !gone.contains(p) {
                gone.push(p.clone());
            }
        }
    }
    Ok(gone)
}

/// `pacman -Si`'s "Installed Size" for each package it names, as written
/// (`123.45 MiB`), read with the C locale.
pub fn sizes(si: &str) -> BTreeMap<String, f64> {
    let mut out = BTreeMap::new();
    let mut name = String::new();
    for l in si.lines() {
        let Some((k, v)) = l.split_once(':') else {
            continue;
        };
        let (k, v) = (k.trim(), v.trim());
        if k == "Name" {
            v.clone_into(&mut name);
        } else if k == "Installed Size" && !name.is_empty() {
            let mut it = v.split_whitespace();
            let n: f64 = it.next().and_then(|n| n.parse().ok()).unwrap_or(0.0);
            let mib = match it.next() {
                Some("B") => n / 1_048_576.0,
                Some("KiB") => n / 1024.0,
                Some("GiB") => n * 1024.0,
                _ => n,
            };
            out.insert(std::mem::take(&mut name), mib);
        }
    }
    out
}

/// A size in MiB the way the Install section shows it.
pub fn size_words(mib: f64) -> String {
    if mib <= 0.0 {
        String::new()
    } else if mib >= 1024.0 {
        format!("{:.1} GB", mib / 1024.0)
    } else {
        format!("{} MB", mib.round().max(1.0))
    }
}

#[derive(Serialize)]
struct Row<'a> {
    #[serde(flatten)]
    app: &'a App,
    installed: bool,
    size: String,
}

#[derive(Serialize)]
struct Listing<'a> {
    sections: &'a [Section],
    apps: Vec<Row<'a>>,
    /// What the first game would add (ADR 0365), for the page's one line.
    drivers32: Drivers32,
}

/// Each installed package's pacman version, read now.
fn installed_versions() -> BTreeMap<String, String> {
    crate::repo::local(Path::new("/"))
        .into_iter()
        .map(|(n, l)| (n, l.version))
        .collect()
}

fn installed_now() -> BTreeSet<String> {
    baseline::installed(Path::new("/"))
}

/// `simurvan apps [--json]`.
pub fn list(json: bool) -> ExitCode {
    let c = match Catalog::load() {
        Ok(c) => c,
        Err(e) => {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    let have = installed_now();
    // Only what installs on this machine (ADR 0365).
    let offered = c.offered(Arch::HOST);
    let missing: BTreeSet<&str> = offered
        .iter()
        .flat_map(|a| a.packages.iter())
        .filter(|p| !have.contains(*p))
        .map(String::as_str)
        .collect();
    // One call for every package not installed; with no synced database
    // the sizes are left out, never guessed.
    let si = if missing.is_empty() {
        String::new()
    } else {
        Command::new("pacman")
            .arg("-Si")
            .args(&missing)
            .env("LC_ALL", "C")
            .output()
            .map(|o| String::from_utf8_lossy(&o.stdout).into_owned())
            .unwrap_or_default()
    };
    let mib = sizes(&si);
    let rows: Vec<Row> = offered
        .iter()
        .map(|&a| {
            let installed = is_installed(a, &have);
            let size = if installed {
                0.0
            } else {
                a.packages
                    .iter()
                    .filter(|p| !have.contains(*p))
                    .map(|p| mib.get(p).copied().unwrap_or(0.0))
                    .sum::<f64>()
                    + a.vendor
                        .as_ref()
                        .and_then(|v| v.file(Arch::HOST))
                        .map_or(0.0, |f| f64::from(f.mb))
            };
            Row {
                app: a,
                installed,
                size: size_words(size),
            }
        })
        .collect();
    let text = if json {
        match serde_json::to_string(&Listing {
            sections: &c.sections,
            apps: rows,
            drivers32: drivers32_for(&offered, &have),
        }) {
            Ok(t) => t + "\n",
            Err(e) => {
                tell!("{e}");
                return ExitCode::from(crate::EXIT_FAILED);
            }
        }
    } else {
        let mut t = String::new();
        for s in &c.sections {
            let _ = writeln!(t, "{}", s.title);
            for r in rows.iter().filter(|r| r.app.section == s.id) {
                let state = if r.installed {
                    "installed".to_owned()
                } else {
                    r.size.clone()
                };
                let _ = writeln!(t, "  {:<12} {:<26} {}", r.app.id, r.app.title, state);
            }
        }
        t
    };
    crate::emit(&text).map_or_else(|c| c, |()| ExitCode::SUCCESS)
}

fn run(cmd: &str, args: &[&str]) -> bool {
    match Command::new(cmd).args(args).status() {
        Ok(s) if s.success() => true,
        Ok(s) => {
            tell!("{cmd} {}: exit {}", args.join(" "), s.code().unwrap_or(-1));
            false
        }
        Err(e) => {
            tell!("{cmd}: {e}");
            false
        }
    }
}

/// The person who asked, under pkexec (`PKEXEC_UID`) or sudo
/// (`SUDO_USER`): the one Docker's group is for.
fn asking_user() -> Option<String> {
    if let Ok(u) = std::env::var("SUDO_USER")
        && !u.is_empty()
        && u != "root"
    {
        return Some(u);
    }
    let uid = std::env::var("PKEXEC_UID").ok()?;
    let out = Command::new("id").args(["-nu", &uid]).output().ok()?;
    let name = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    (!name.is_empty() && name != "root").then_some(name)
}

/// `simurvan apps add ID...`. Needs root.
pub fn add(ids: &[String]) -> ExitCode {
    let c = match Catalog::load() {
        Ok(c) => c,
        Err(e) => {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    let plan = match plan_add(&c, ids, &installed_now(), Arch::HOST) {
        Ok(p) => p,
        Err(e) => {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_USAGE);
        }
    };
    // A vendor app added again at an older version is made anew at its pin.
    let versions = installed_versions();
    for id in stale_vendor(&c, ids, &versions) {
        if !plan.vendor.contains(&id) {
            say!("{id}: making the version Simurvan pins now over the one installed.");
        }
    }
    if !plan.install.is_empty() {
        if !plan.remove_first.is_empty() {
            // Under the update lock, as `apps remove` (its `remove_on`);
            // freed before the update below takes it again.
            let _lock = match update::lock_for_change(&Machine::system()) {
                Ok(l) => l,
                Err(e) => return crate::sys_cmds::fail(&e),
            };
            // Read again under the lock: an update may have changed it.
            let have = installed_now();
            for p in plan.remove_first.iter().filter(|p| have.contains(*p)) {
                say!("Taking out {p}: Docker's own `docker` replaces it.");
                if !run("pacman", &["-R", "--noconfirm", p]) {
                    return ExitCode::from(crate::EXIT_FAILED);
                }
            }
        }
        say!("Installing {}", plan.install.join(" "));
        let code = crate::sys_cmds::update(false, true, None, plan.install.clone(), false);
        if !crate::sys_cmds::kept(code) {
            return code;
        }
    }
    for id in ids {
        let Ok(app) = c.find(id) else { continue };
        let Some(recipe) = &app.vendor else { continue };
        let machine = Machine::system();
        // Under the update lock, as `apps remove`: no update, undo or
        // rollback runs beside pacman -U (ADR 0366). What is installed is
        // read again under it, so a removal since the plan is made good
        // and a pin already there is left alone.
        let _lock = match update::lock_for_change(&machine) {
            Ok(l) => l,
            Err(e) => return crate::sys_cmds::fail(&e),
        };
        if vendor_to_make(&c, std::slice::from_ref(id), &installed_versions()).is_empty() {
            continue;
        }
        if let Err(e) = vendor::install_on(&machine, &app.id, &app.title, recipe) {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    }
    if plan.docker {
        // Docker's engine starts on first use; the person may use it
        // without sudo, as on any developer's machine (ADR 0234).
        if !run("systemctl", &["enable", "--now", "docker.socket"]) {
            return ExitCode::from(crate::EXIT_FAILED);
        }
        if let Some(u) = asking_user()
            && run("usermod", &["-aG", "docker", &u])
        {
            say!("{u} is in the docker group from the next login.");
        }
    }
    say!("Installed: {}", ids.join(" "));
    ExitCode::SUCCESS
}

/// `simurvan apps remove ID...`. Needs root.
pub fn remove(ids: &[String]) -> ExitCode {
    let c = match Catalog::load() {
        Ok(c) => c,
        Err(e) => {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_FAILED);
        }
    };
    remove_on(&Machine::system(), &c, ids, installed_now)
}

/// [`remove`] on `m`, whose programs it runs, `installed` reading what is
/// installed.
///
/// The update lock is taken first, only when no update or rollback is
/// unfinished ([`update::lock_for_change`]), and held from the read of
/// what is installed to pacman's end: pacman's own lock covers only its
/// transaction, so an update finishing between that read and the removal
/// could install an app whose package the removal then takes (a list read
/// before OBS went in takes qt6ct with Krita), and an update's checks,
/// undo or a rollback must never restore files beside the removal, or
/// take back one already reported done. The lock is never waited for: a
/// held one is refused at once (exit 1, docs/CLI.md), with nothing read
/// or changed and Docker left running.
fn remove_on<E: Exec>(
    m: &Machine<E>,
    c: &Catalog,
    ids: &[String],
    installed: impl FnOnce() -> BTreeSet<String>,
) -> ExitCode {
    let _lock = match update::lock_for_change(m) {
        Ok(l) => l,
        Err(e) => return crate::sys_cmds::fail(&e),
    };
    let gone = match plan_remove(c, ids, &installed(), &base_set(m.arch)) {
        Ok(g) => g,
        Err(e) => {
            tell!("{e}");
            return ExitCode::from(crate::EXIT_USAGE);
        }
    };
    if gone.is_empty() {
        say!("Nothing to remove.");
        return ExitCode::SUCCESS;
    }
    if gone.iter().any(|p| p == "docker") {
        let _ = run_on(
            m,
            "systemctl",
            &["disable", "--now", "docker.socket", "docker.service"],
        );
    }
    say!("Removing {}", gone.join(" "));
    let mut args = vec!["-Rns", "--noconfirm"];
    args.extend(gone.iter().map(String::as_str));
    if !run_on(m, "pacman", &args) {
        return ExitCode::from(crate::EXIT_FAILED);
    }
    say!("Removed: {}", ids.join(" "));
    ExitCode::SUCCESS
}

/// [`run`] through `m`'s runner.
fn run_on<E: Exec>(m: &Machine<E>, cmd: &str, args: &[&str]) -> bool {
    match m.exec.live(cmd, args) {
        Ok(0) => true,
        Ok(code) => {
            tell!("{cmd} {}: exit {code}", args.join(" "));
            false
        }
        Err(e) => {
            tell!("{cmd}: {e}");
            false
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;

    fn set(v: &[&str]) -> BTreeSet<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }
    fn ids(v: &[&str]) -> Vec<String> {
        v.iter().map(|s| (*s).to_owned()).collect()
    }

    #[test]
    fn the_shipped_list_is_whole() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        assert_eq!(c.sections.len(), 9);
        // Games after a gap (ADR 0365), then AI (ADR 0366), last.
        let n = c.sections.len();
        let games = &c.sections[n - 2];
        assert!(games.id == "games" && games.apart);
        assert_eq!(c.sections[n - 1].id, "ai");
        assert_eq!(c.sections.iter().filter(|s| s.apart).count(), 1);
        assert!(c.apps.len() >= 40, "{}", c.apps.len());
        for s in &c.sections {
            assert!(
                c.apps.iter().any(|a| a.section == s.id),
                "{} is empty",
                s.id
            );
        }
        // Each language brings what the editor needs where Arch has it.
        let rust = c.find("rust").expect("rust");
        assert!(rust.packages.contains(&"rust-analyzer".to_owned()));
        let go = c.find("go").expect("go");
        assert!(go.packages.contains(&"gopls".to_owned()));
    }

    #[test]
    fn a_broken_list_is_refused_with_its_reason() {
        let base = r#"{"sections":[{"id":"s","title":"S","icon":"code"}],"apps":[APPS]}"#;
        let with = |apps: &str| base.replace("APPS", apps);
        let one =
            r#"{"id":"a","title":"A","icon":"glyph:a","section":"s","about":"","packages":["x"]}"#;
        assert!(Catalog::parse(&with(one)).is_ok());
        let twice = format!("{one},{one}");
        assert!(Catalog::parse(&with(&twice)).unwrap_err().contains("twice"));
        let nowhere = one.replace("\"s\"", "\"t\"");
        assert!(
            Catalog::parse(&with(&nowhere))
                .unwrap_err()
                .contains("no section")
        );
        let empty = one.replace("[\"x\"]", "[]");
        assert!(
            Catalog::parse(&with(&empty))
                .unwrap_err()
                .contains("no packages")
        );
        let flag = one.replace("[\"x\"]", "[\"--asroot\"]");
        assert!(
            Catalog::parse(&with(&flag))
                .unwrap_err()
                .contains("no package name")
        );
        let base_pkg = one.replace("[\"x\"]", "[\"neovim\"]");
        assert!(
            Catalog::parse(&with(&base_pkg))
                .unwrap_err()
                .contains("base set")
        );
        // ADR 0365: an icon of a known kind, and only the needs there are.
        for bad in [
            "",
            "glyph:",
            "png:steam",
            "mark:Steam",
            "letters:",
            "letters:toolong",
        ] {
            let icon = one.replace("glyph:a", bad);
            assert!(
                Catalog::parse(&with(&icon)).unwrap_err().contains("icon"),
                "{bad:?}"
            );
        }
        let need = one.replace("\"packages\"", "\"needs\":[\"drivers64\"],\"packages\"");
        assert!(Catalog::parse(&with(&need)).unwrap_err().contains("need"));
        let good = one.replace(
            "\"packages\"",
            "\"needs\":[\"drivers32\"],\"arch\":[\"x86_64\"],\"packages\"",
        );
        assert!(Catalog::parse(&with(&good)).is_ok());
    }

    #[test]
    fn an_app_that_runs_32_bit_programs_is_for_x86_64_only() {
        // ADR 0365: aarch64 has no [multilib] (ADR 0240 decision 3), so an
        // app asking for drivers32 or carrying a lib32 package says it is
        // for x86_64 only, and an arch is one Simurvan is built for.
        let base = r#"{"sections":[{"id":"s","title":"S","icon":"code"}],"apps":[APPS]}"#;
        let with = |apps: &str| base.replace("APPS", apps);
        let one =
            r#"{"id":"a","title":"A","icon":"glyph:a","section":"s","about":"","packages":["x"]}"#;
        let needs = one.replace("\"packages\"", "\"needs\":[\"drivers32\"],\"packages\"");
        assert!(
            Catalog::parse(&with(&needs))
                .unwrap_err()
                .contains("x86_64 only")
        );
        let lib32 = one.replace("[\"x\"]", "[\"x\",\"lib32-x\"]");
        assert!(
            Catalog::parse(&with(&lib32))
                .unwrap_err()
                .contains("x86_64 only")
        );
        let both = lib32.replace(
            "\"packages\"",
            "\"arch\":[\"x86_64\",\"aarch64\"],\"packages\"",
        );
        assert!(
            Catalog::parse(&with(&both))
                .unwrap_err()
                .contains("x86_64 only")
        );
        let fine = needs.replace("\"packages\"", "\"arch\":[\"x86_64\"],\"packages\"");
        assert!(Catalog::parse(&with(&fine)).is_ok());
        let odd = one.replace("\"packages\"", "\"arch\":[\"riscv64\"],\"packages\"");
        assert!(Catalog::parse(&with(&odd)).unwrap_err().contains("riscv64"));
    }

    #[test]
    fn aarch64_is_offered_only_what_installs_there() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        // Steam, Wine, Lutris (drivers32), MangoHud and GameMode (lib32)
        // and Heroic (its recipe is arch=(x86_64)) are x86_64's only.
        for id in ["steam", "heroic", "lutris", "wine", "mangohud", "gamemode"] {
            let a = c.find(id).expect(id);
            assert!(a.offered_on(Arch::X86_64), "{id}");
            assert!(!a.offered_on(Arch::Aarch64), "{id}");
        }
        let arm = c.offered(Arch::Aarch64);
        assert!(
            arm.iter()
                .all(|a| a.needs.is_empty() && !a.packages.iter().any(|p| p.starts_with("lib32-")))
        );
        assert!(arm.iter().any(|a| a.id == "retroarch"));
        assert_eq!(c.offered(Arch::X86_64).len(), c.apps.len());
        // Asked for anyway, it is refused with the reason, nothing planned.
        let have = set(&["mesa"]);
        let e = plan_add(&c, &ids(&["firefox", "steam"]), &have, Arch::Aarch64).unwrap_err();
        assert!(e.contains("steam") && e.contains("aarch64"), "{e}");
        assert!(plan_add(&c, &ids(&["firefox"]), &have, Arch::Aarch64).is_ok());
        // With no game there that needs them, the page is told of no
        // 32-bit drivers to add.
        assert_eq!(drivers32_for(&arm, &have), Drivers32::default());
        let x86 = c.offered(Arch::X86_64);
        assert_eq!(drivers32_for(&x86, &have).packages, ids(&["lib32-mesa"]));
    }

    #[test]
    fn steam_takes_the_machines_own_32_bit_vulkan_driver_never_pacmans_pick() {
        // Steam needs lib32-vulkan-driver (ADR 0365): the machine's own
        // 32-bit Vulkan driver, there already or added with drivers32;
        // where there is none, adding it is refused with the reason and
        // pacman is never left to choose a provider.
        let c = Catalog::parse(CATALOG).expect("apps.json");
        assert!(
            c.find("steam")
                .expect("steam")
                .needs
                .contains(&VULKAN32.to_owned())
        );
        let p = plan_add(
            &c,
            &ids(&["steam"]),
            &set(&["mesa", "vulkan-radeon"]),
            Arch::X86_64,
        )
        .expect("plan");
        assert!(p.install.contains(&"lib32-vulkan-radeon".to_owned()));
        let have = set(&["mesa", "lib32-mesa", "vulkan-intel", "lib32-vulkan-intel"]);
        assert!(plan_add(&c, &ids(&["steam"]), &have, Arch::X86_64).is_ok());
        // The NVIDIA 580 driver has no 32-bit part yet.
        let legacy = set(&["mesa", "nvidia-580xx-utils"]);
        let e = plan_add(&c, &ids(&["steam"]), &legacy, Arch::X86_64).unwrap_err();
        assert!(e.contains("NVIDIA 580") && e.contains("32-bit"), "{e}");
        // No Vulkan driver of its own at all: refused, said plainly.
        let e = plan_add(&c, &ids(&["wine", "steam"]), &set(&["mesa"]), Arch::X86_64).unwrap_err();
        assert!(e.contains("Steam") && e.contains("Vulkan"), "{e}");
        // Wine needs no Vulkan driver: still added there.
        let p = plan_add(&c, &ids(&["wine"]), &legacy, Arch::X86_64).expect("plan");
        assert_eq!(p.install[0], "lib32-mesa");
        // A need is only one there is, and vulkan32 runs 32-bit programs.
        let base = r#"{"sections":[{"id":"s","title":"S","icon":"code"}],"apps":[APPS]}"#;
        let one = r#"{"id":"a","title":"A","icon":"glyph:a","section":"s","about":"","needs":["drivers32","vulkan32"],"packages":["x"]}"#;
        assert!(
            Catalog::parse(&base.replace("APPS", one))
                .unwrap_err()
                .contains("x86_64 only")
        );
        let fine = one.replace("\"packages\"", "\"arch\":[\"x86_64\"],\"packages\"");
        assert!(Catalog::parse(&base.replace("APPS", &fine)).is_ok());
    }

    #[test]
    fn drivers32_follow_the_machines_own_64_bit_drivers() {
        let d = drivers32(&set(&["mesa", "vulkan-radeon"]));
        assert_eq!(d.packages, ids(&["lib32-mesa", "lib32-vulkan-radeon"]));
        assert_eq!(d.graphics, ids(&["AMD Radeon"]));
        // What is there already is not asked for again; several graphics
        // are each named once.
        let d = drivers32(&set(&[
            "mesa",
            "lib32-mesa",
            "vulkan-intel",
            "nvidia-utils",
        ]));
        assert_eq!(
            d.packages,
            ids(&["lib32-vulkan-intel", "lib32-nvidia-utils"])
        );
        assert_eq!(d.graphics, ids(&["Intel graphics", "NVIDIA"]));
        // Nothing to add, nothing named: the page then says nothing.
        let d = drivers32(&set(&[
            "mesa",
            "lib32-mesa",
            "vulkan-radeon",
            "lib32-vulkan-radeon",
        ]));
        assert!(d.packages.is_empty() && d.graphics.is_empty());
    }

    #[test]
    fn a_game_brings_the_32_bit_drivers_first_and_only_once() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let have = set(&["mesa", "vulkan-radeon"]);
        let p = plan_add(&c, &ids(&["steam", "wine"]), &have, Arch::X86_64).expect("plan");
        assert_eq!(p.install[..2], ids(&["lib32-mesa", "lib32-vulkan-radeon"]));
        assert_eq!(p.install.iter().filter(|x| *x == "lib32-mesa").count(), 1);
        assert!(p.install.contains(&"steam".to_owned()) && p.install.contains(&"wine".to_owned()));
        // An app that runs no 32-bit program brings none.
        let p = plan_add(&c, &ids(&["firefox"]), &have, Arch::X86_64).expect("plan");
        assert!(!p.install.iter().any(|x| x.starts_with("lib32-")));
    }

    #[test]
    fn add_installs_only_what_is_missing_and_replaces_podmans_docker() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let have = set(&["lldb", "podman-docker"]);
        let p = plan_add(&c, &ids(&["rust"]), &have, Arch::X86_64).expect("plan");
        assert_eq!(p.install, ids(&["rust", "rust-analyzer"]));
        assert!(p.remove_first.is_empty() && !p.docker);
        let p = plan_add(&c, &ids(&["docker"]), &have, Arch::X86_64).expect("plan");
        assert_eq!(p.remove_first, ids(&["podman-docker"]));
        assert!(p.docker && p.install.contains(&"docker".to_owned()));
        assert!(plan_add(&c, &ids(&["nope"]), &have, Arch::X86_64).is_err());
    }

    /// AI (ADR 0366): two tabs, Terminal and Apps, every app in one; the
    /// apps whose licence forbids passing them on come by the vendor lane,
    /// the rest from Arch.
    #[test]
    fn ai_has_a_terminal_tab_and_an_apps_tab() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let ai = c.sections.iter().find(|s| s.id == "ai").expect("ai");
        let tabs: Vec<(&str, &str)> = ai
            .tabs
            .iter()
            .map(|t| (t.id.as_str(), t.title.as_str()))
            .collect();
        assert_eq!(tabs, [("terminal", "Terminal"), ("apps", "Apps")]);
        let in_tab = |t: &str| -> Vec<&str> {
            c.apps
                .iter()
                .filter(|a| a.section == "ai" && a.tab == t)
                .map(|a| a.id.as_str())
                .collect()
        };
        assert_eq!(
            in_tab("terminal"),
            [
                "claude-code",
                "codex",
                "gemini-cli",
                "opencode",
                "qwen-code",
                "copilot-cli",
                "cursor-cli"
            ]
        );
        assert_eq!(
            in_tab("apps"),
            ["claude-desktop", "lm-studio", "ollama", "opencode-desktop"]
        );
        let vendor: Vec<&str> = c
            .apps
            .iter()
            .filter(|a| a.vendor.is_some())
            .map(|a| a.id.as_str())
            .collect();
        assert_eq!(
            vendor,
            [
                "claude-code",
                "copilot-cli",
                "cursor-cli",
                "claude-desktop",
                "lm-studio"
            ]
        );
        let codex = c.find("codex").expect("codex");
        assert_eq!(codex.packages, ids(&["openai-codex"]));
        // A tab outside its section's, or a section without tabs, refused.
        let bad = CATALOG.replace("\"tab\": \"terminal\"", "\"tab\": \"shell\"");
        assert!(Catalog::parse(&bad).unwrap_err().contains("no tab"));
    }

    #[test]
    fn a_vendor_app_is_made_after_its_packages_and_removed_whole() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let have = set(&[]);
        let p = plan_add(&c, &ids(&["lm-studio", "codex"]), &have, Arch::X86_64).expect("plan");
        // unsquashfs comes first, through the update; then the file.
        assert_eq!(p.install, ids(&["squashfs-tools", "openai-codex"]));
        assert_eq!(p.vendor, ids(&["lm-studio"]));
        let lms = c.find("lm-studio").expect("lm-studio");
        assert!(!is_installed(lms, &set(&["squashfs-tools"])));
        let have = set(&["squashfs-tools", "simurvan-vendor-lm-studio"]);
        assert!(is_installed(lms, &have));
        let again = plan_add(&c, &ids(&["lm-studio"]), &have, Arch::X86_64).expect("plan");
        assert_eq!(again.vendor, Vec::<String>::new());
        let gone = plan_remove(&c, &ids(&["lm-studio"]), &have, &BTreeSet::new()).expect("plan");
        assert_eq!(gone, ids(&["squashfs-tools", "simurvan-vendor-lm-studio"]));
        // Offered on an arch only where the vendor ships a file for it.
        let mut one = c.clone();
        for a in &mut one.apps {
            if let Some(v) = &mut a.vendor {
                v.files.remove("aarch64");
            }
        }
        assert!(
            one.offered(Arch::Aarch64)
                .iter()
                .all(|a| a.vendor.is_none())
        );
        assert!(plan_add(&one, &ids(&["claude-code"]), &set(&[]), Arch::Aarch64).is_err());
        // Every recipe follows the lane's rules.
        for a in c.apps.iter().filter(|a| a.vendor.is_some()) {
            assert!(a.vendor.as_ref().unwrap().check(&a.id).is_ok(), "{}", a.id);
        }
    }

    #[test]
    fn adding_a_vendor_app_again_makes_the_newer_pin() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let pin = c
            .find("lm-studio")
            .unwrap()
            .vendor
            .as_ref()
            .unwrap()
            .version
            .clone();
        let at = |v: &str| -> BTreeMap<String, String> {
            [("simurvan-vendor-lm-studio".to_owned(), v.to_owned())]
                .into_iter()
                .collect()
        };
        assert_eq!(
            stale_vendor(&c, &ids(&["lm-studio"]), &at("0.4.31.1-1")),
            ids(&["lm-studio"])
        );
        assert_eq!(
            stale_vendor(&c, &ids(&["lm-studio"]), &at(&format!("{pin}-1"))),
            Vec::<String>::new()
        );
        // Not installed: plan_add makes it; not this.
        assert_eq!(
            stale_vendor(&c, &ids(&["lm-studio", "codex"]), &BTreeMap::new()),
            Vec::<String>::new()
        );
    }

    #[test]
    fn under_the_lock_each_requested_vendor_app_is_made_unless_its_pin_is_there() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        let pin = c
            .find("lm-studio")
            .unwrap()
            .vendor
            .as_ref()
            .unwrap()
            .version
            .clone();
        let at = |v: &str| -> BTreeMap<String, String> {
            [("simurvan-vendor-lm-studio".to_owned(), v.to_owned())]
                .into_iter()
                .collect()
        };
        let want = ids(&["lm-studio", "codex"]);
        // Removed since the plan was made: made again.
        assert_eq!(
            vendor_to_make(&c, &want, &BTreeMap::new()),
            ids(&["lm-studio"])
        );
        assert_eq!(vendor_to_make(&c, &want, &at("0.1-1")), ids(&["lm-studio"]));
        assert_eq!(
            vendor_to_make(&c, &want, &at(&format!("{pin}-1"))),
            Vec::<String>::new()
        );
    }

    #[test]
    fn remove_keeps_what_another_installed_app_or_the_base_set_has() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        // Rust and C/C++ both have LLDB: removing Rust keeps it.
        let have = set(&[
            "rust",
            "rust-analyzer",
            "lldb",
            "clang",
            "cmake",
            "ninja",
            "gdb",
        ]);
        let gone = plan_remove(&c, &ids(&["rust"]), &have, &BTreeSet::new()).expect("plan");
        assert_eq!(gone, ids(&["rust", "rust-analyzer"]));
        let gone = plan_remove(&c, &ids(&["rust", "cpp"]), &have, &BTreeSet::new()).expect("plan");
        assert!(gone.contains(&"lldb".to_owned()));
        let gone = plan_remove(&c, &ids(&["rust"]), &have, &set(&["rust"])).expect("plan");
        assert_eq!(gone, ids(&["rust-analyzer"]));
    }

    /// ADR 0237: every Qt app brings qt6ct, through which it takes the
    /// theme's palette; removing one keeps it while another has it.
    #[test]
    fn every_qt_app_brings_qt6ct_and_keeps_it_for_the_others() {
        let c = Catalog::parse(CATALOG).expect("apps.json");
        for id in ["krita", "obs", "kdenlive", "qutebrowser", "telegram"] {
            let a = c.find(id).expect(id);
            assert!(a.packages.contains(&"qt6ct".to_owned()), "{id}");
        }
        let qt: Vec<&str> = c
            .apps
            .iter()
            .filter(|a| a.packages.iter().any(|p| p == "qt6ct"))
            .map(|a| a.id.as_str())
            .collect();
        // Games' Qt 6 apps too (Prism Launcher, RetroArch, Dolphin, and
        // GOverlay through qt6pas); mGBA is Qt 5, which qt6ct does not
        // theme (ADR 0365).
        assert_eq!(
            qt,
            [
                "qutebrowser",
                "krita",
                "obs",
                "kdenlive",
                "telegram",
                "prismlauncher",
                "retroarch",
                "dolphin",
                "goverlay"
            ]
        );
        let have = set(&["krita", "obs-studio", "qt6ct"]);
        let gone = plan_remove(&c, &ids(&["krita"]), &have, &BTreeSet::new()).expect("plan");
        assert_eq!(gone, ids(&["krita"]));
        let have = set(&["krita", "qt6ct"]);
        let gone = plan_remove(&c, &ids(&["krita"]), &have, &BTreeSet::new()).expect("plan");
        assert_eq!(gone, ids(&["krita", "qt6ct"]));
    }

    /// Records the programs it is asked to run; each one succeeds.
    #[derive(Default)]
    struct Ran(std::cell::RefCell<Vec<String>>);
    impl Exec for Ran {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            self.0
                .borrow_mut()
                .push(format!("{program} {}", args.join(" ")));
            Ok(String::new())
        }
        fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
            self.output(program, args).map(|_| 0)
        }
    }

    fn machine(root: &Path) -> Machine<Ran> {
        Machine {
            root: root.to_path_buf(),
            exec: Ran::default(),
            arch: Arch::X86_64,
        }
    }

    /// Audit (root boundaries): `apps remove` stopped Docker and ran
    /// `pacman -Rns` without the update lock, so an update's checks, undo
    /// or a rollback could restore files beside the removal. It now takes
    /// the lock before it reads what is installed, refused at once while
    /// held or while an update or a rollback is unfinished, with nothing
    /// run (review of this fix: the list was read before the lock).
    #[test]
    fn remove_waits_for_no_update_and_changes_nothing_beside_one() {
        let cat = Catalog::parse(CATALOG).expect("apps.json");
        let have = set(&["docker", "docker-compose", "docker-buildx"]);
        let tmp = tempfile::tempdir().unwrap();
        let m = machine(tmp.path());

        // An update holds the lock: refused, Docker left running.
        let lock_dir = tmp.path().join("run/simurvan/lock");
        std::fs::create_dir_all(&lock_dir).unwrap();
        let held = std::fs::OpenOptions::new()
            .create(true)
            .truncate(false)
            .write(true)
            .open(lock_dir.join("update"))
            .unwrap();
        held.try_lock().unwrap();
        let code = remove_on(&m, &cat, &ids(&["docker"]), || have.clone());
        assert_eq!(code, ExitCode::from(crate::EXIT_FAILED));
        assert!(m.exec.0.borrow().is_empty(), "{:?}", m.exec.0.borrow());
        drop(held);

        // An update cut off before its verdict: refused until --recover.
        let journal = tmp.path().join("var/lib/simurvan/update");
        std::fs::create_dir_all(&journal).unwrap();
        std::fs::write(journal.join("journal"), "version=1\nphase=pacman\npre=6\n").unwrap();
        let code = remove_on(&m, &cat, &ids(&["docker"]), || have.clone());
        assert_eq!(code, ExitCode::from(crate::EXIT_FAILED));
        assert!(m.exec.0.borrow().is_empty(), "{:?}", m.exec.0.borrow());
        std::fs::remove_file(journal.join("journal")).unwrap();

        // A rollback cut off: refused too.
        let snaps = tmp.path().join(".snapshots");
        std::fs::create_dir_all(&snaps).unwrap();
        std::fs::write(snaps.join(".simurvan-rollback"), "x").unwrap();
        let code = remove_on(&m, &cat, &ids(&["docker"]), || have.clone());
        assert_eq!(code, ExitCode::from(crate::EXIT_FAILED));
        assert!(m.exec.0.borrow().is_empty(), "{:?}", m.exec.0.borrow());
        std::fs::remove_file(snaps.join(".simurvan-rollback")).unwrap();

        // Nothing in the way: what is installed read under the lock (no
        // update can install an app between the read and the removal),
        // Docker stopped, then its packages out, and the lock free again
        // for the next update.
        let mut read_under_lock = false;
        let code = remove_on(&m, &cat, &ids(&["docker"]), || {
            read_under_lock = update::lock_for_change(&m).is_err();
            have.clone()
        });
        assert!(
            read_under_lock,
            "the installed list was read without the lock"
        );
        assert_eq!(code, ExitCode::SUCCESS);
        let ran = m.exec.0.borrow().clone();
        assert_eq!(ran.len(), 2, "{ran:?}");
        assert!(ran[0].starts_with("systemctl disable --now docker.socket"));
        assert!(ran[1].starts_with("pacman -Rns --noconfirm docker"));
        assert!(update::lock_for_change(&m).is_ok());
    }

    #[test]
    fn sizes_are_read_from_pacman_and_said_plainly() {
        let si = "Name            : rust\nInstalled Size  : 435.20 MiB\n\nName            : zls\nInstalled Size  : 900.00 KiB\n\nName            : jdk\nInstalled Size  : 1.50 GiB\n";
        let s = sizes(si);
        assert!((s["rust"] - 435.2).abs() < 0.01);
        assert!((s["zls"] - 0.8789).abs() < 0.01);
        assert!((s["jdk"] - 1536.0).abs() < 0.01);
        assert_eq!(size_words(435.2), "435 MB");
        assert_eq!(size_words(0.3), "1 MB");
        assert_eq!(size_words(1536.0), "1.5 GB");
        assert_eq!(size_words(0.0), "");
    }
}
