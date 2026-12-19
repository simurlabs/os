//! The hardware plan, applied by the install (ADR 0042 H2a).
//!
//! [`crate::hardware_plan`] says what this machine needs; this module
//! decides, row by row, what of it the install puts on the disk, and keeps
//! the account of it. It is pure: what is available and what is installed
//! come in as arguments, so every decision is tested on recorded machines
//! (`tests/fixtures/hardware/`); [`crate::steps`] runs the commands.
//!
//! The rules, so that the hardware never costs an install:
//!
//! * **A row is applied whole or not at all.** Its packages, kernel
//!   arguments, module lines and services go together: a service is never
//!   enabled, nor a driver's argument written, for a package that is not
//!   there. A row is left *pending*, with the reason, when it names
//!   packages of Simurvan's own repository (`simurvan`, ADR 0042 H2b: built
//!   for `[simurvan]`, but the install reads only Simurvan's snapshot of
//!   Arch and the medium, so it cannot take them yet), or when one of its
//!   packages cannot come with this install (not in Simurvan's snapshot of
//!   Arch, not in the system image on the medium, or refused by pacman
//!   together with the base set).
//! * **Not free software from its own repository** (`nonfree`, ADR 0043).
//!   A row's `nonfree` packages come from `[simurvan-nonfree]` only, and
//!   only into an install that downloads its packages: the install reads
//!   that repository for the pacstrap transaction when such a row fired,
//!   pacman resolves the row with the base set first (the modules'
//!   `linux=` must be the linux this install installs), and the row is
//!   pending, with why, whenever any of that cannot happen (an install from
//!   the system image, the repository unreachable or not published for the
//!   channel, no build for this linux). The new system's `pacman.conf`
//!   gets `[simurvan-nonfree]` only when one of its packages is installed.
//! * **The base set is never put at risk.** Every failure of the hardware
//!   part (the table, the machine unreadable, a package check, the download,
//!   the transaction, a file, a service, a conflicting kernel argument)
//!   falls back to the base set and says why ([`Decision::fall_back`]); it
//!   never fails the install.
//! * **One transaction.** Without the system image the plan's packages go
//!   into the same `pacstrap` as the base set; with it (ADR 0027) nothing is
//!   downloaded, so only what the image already holds counts.
//! * **Checked after.** A package pacman said it installed but the new
//!   system's database does not list demotes its row ([`Decision::verify`]).
//! * **Kept.** The whole decision, the plan it came from and what was
//!   written ([`RECORD`]) stays on the new system, for H3's check at boot,
//!   `simurvan` and bug reports; the same lines are in the install's journal.

use crate::hardware_plan::{Plan, Row, TABLE, Table};
use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::BTreeSet;
use std::fmt::Write as _;
use std::path::Path;

/// The decision as the new system keeps it (JSON, [`Decision::to_json`]).
pub const RECORD: &str = "/var/lib/simurvan/hardware-plan.json";
/// What a damaged [`RECORD`] is kept as, beside it, when the boot makes it
/// again (ADR 0067): `hardware-plan.json.damaged`, or with `-<seconds>`
/// after it when one is already kept.
pub const DAMAGED_SUFFIX: &str = ".damaged";

/// How a [`RECORD`] that does not parse is damaged, in a person's words:
/// `empty` or `cut short` (what a power cut leaves of a file written just
/// before it) or `not a hardware plan record: <parser's reason>`.
pub fn damage(text: &str, e: &serde_json::Error) -> String {
    if text.trim().is_empty() {
        "empty".to_owned()
    } else if e.is_eof() {
        format!("cut short: {e}")
    } else {
        format!("not a hardware plan record: {e}")
    }
}
/// The one file the plan's module lines go to ([`Decision::modprobe_conf`]);
/// the later path writes the same file from the same function
/// (`simurvan_system::hardware_rows`, the update's `modprobe` fact).
pub const MODPROBE: &str = simurvan_system::hardware_rows::MODPROBE;
/// [`RECORD`]'s format. 2 (ADR 0042 H2b): the packages of Simurvan's own
/// repository are `simurvan` in each row and in the plan (1 called them
/// `aur`). 3 (ADR 0043): `nonfree` in each row, the plan and the decision,
/// and `nonfree_repo`. 4 (ADR 0045): `later` in each row (the first boot
/// with a network installs it) and in the decision, and `cached` (what came
/// from the medium's driver cache).
pub const FORMAT: u32 = 4;
/// The repository a row's `nonfree` packages come from (ADR 0043).
pub const NONFREE_REPO: &str = "simurvan-nonfree";

/// How the new system's packages reach it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
#[serde(rename_all = "kebab-case")]
pub enum Source {
    /// pacstrap from Simurvan's snapshot of Arch: the plan's packages join
    /// the base set's transaction.
    Pacstrap,
    /// The system image on the medium (ADR 0027): nothing is downloaded,
    /// so a package the image does not hold waits.
    Image,
    /// Not an install: the record was damaged and made again at boot from
    /// the hardware found and the packages installed then (ADR 0067). It
    /// installed nothing; a row whose packages were not installed waits
    /// for the first boot with a network.
    Rebuilt,
}

/// What became of one row that fired.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct RowOutcome {
    pub row: String,
    pub reason: String,
    pub because: Vec<String>,
    /// `applied` or `pending`.
    pub status: &'static str,
    /// Why it is pending.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub why: Option<String>,
    /// Pending only until the first boot with a network (ADR 0045):
    /// `simurvan-hardware-later` installs its packages from the machine's
    /// own snapshot then, and the row is applied whole.
    pub later: bool,
    pub packages: Vec<String>,
    pub simurvan: Vec<String>,
    /// From `[simurvan-nonfree]` (ADR 0043).
    pub nonfree: Vec<String>,
    pub cmdline: Vec<String>,
    pub modprobe: Vec<String>,
    pub services: Vec<String>,
    /// Kernel modules its packages build with DKMS (ADR 0068 decision 3):
    /// checked for every installed kernel once its packages are in.
    #[serde(skip_serializing_if = "Vec::is_empty")]
    pub dkms: Vec<String>,
}

impl RowOutcome {
    pub(crate) fn applied(&self) -> bool {
        self.status == APPLIED
    }

    pub(crate) fn pend(&mut self, why: String) {
        if self.applied() {
            self.status = PENDING;
            self.why = Some(why);
        }
    }

    /// Pending for `why`, and installed on the first boot with a network
    /// (ADR 0045): only for a row whose packages that can reach (Arch's
    /// snapshot, `[simurvan-nonfree]`), never one of `[simurvan]`.
    pub(crate) fn pend_later(&mut self, why: String) {
        if self.applied() {
            self.pend(why);
            self.later = self.simurvan.is_empty();
        }
    }

    /// Whether the row gives anything at all (a row with only a note gives
    /// nothing to apply).
    pub(crate) fn gives(&self) -> bool {
        !(self.packages.is_empty()
            && self.simurvan.is_empty()
            && self.nonfree.is_empty()
            && self.cmdline.is_empty()
            && self.modprobe.is_empty()
            && self.services.is_empty())
    }
}

const APPLIED: &str = "applied";
const PENDING: &str = "pending";

/// `[simurvan-nonfree]` as the install read it (ADR 0043).
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct NonfreeRepo {
    /// Its `Server`, the channel's `-nonfree` release on GitHub.
    pub server: String,
    /// The linux of this install's transaction: the version the modules'
    /// exact `linux=` dependency was resolved against.
    pub linux: Option<String>,
    /// Whether the new system's `/etc/pacman.conf` has the section (only
    /// when one of its packages was installed), so its updates arrive.
    pub in_pacman_conf: bool,
}

/// How a row's packages are checked: `arch` for the packages of Arch's
/// repositories a row adds to the base set, `nonfree` for a row with
/// `[simurvan-nonfree]` packages (its Arch packages missing from the base
/// set, then its nonfree ones), together. Each answers `Err` with the
/// reason when they cannot come with this install.
pub struct Checks<'a> {
    pub arch: &'a mut ArchCheck<'a>,
    pub nonfree: &'a mut NonfreeCheck<'a>,
}

/// [`Checks::arch`]: a row's packages of Arch's repositories.
pub type ArchCheck<'a> = dyn FnMut(&[String]) -> Result<(), String> + 'a;
/// [`Checks::nonfree`]: a row's missing Arch packages, then its
/// `[simurvan-nonfree]` packages.
pub type NonfreeCheck<'a> = dyn FnMut(&[String], &[String]) -> Result<(), String> + 'a;

impl std::fmt::Debug for Checks<'_> {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Checks")
    }
}

/// What the install does with the hardware plan, and what it did.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Decision {
    pub format: u32,
    /// The SHA-256 of the table the plan was made with: the same table and
    /// the same machine give the same plan (ADR 0042 decision 2).
    pub table_sha256: String,
    pub simurvan_version: String,
    pub arch: String,
    pub source: Source,
    /// The plan exactly as the matcher gave it (`simurvan hardware plan
    /// --json`), or empty when it could not be made.
    pub plan: Plan,
    /// Every row that fired, in the table's order.
    pub rows: Vec<RowOutcome>,
    /// The applied rows' packages from Arch's repositories, each once.
    pub packages: Vec<String>,
    /// The applied rows' packages from `[simurvan-nonfree]` (ADR 0043),
    /// each once.
    pub nonfree: Vec<String>,
    /// `[simurvan-nonfree]` as the install read it; `None` when no row
    /// needed it, or it was not read.
    pub nonfree_repo: Option<NonfreeRepo>,
    /// The packages the install added to the base set: with pacstrap,
    /// those of `packages` the base set lacks, then `nonfree`, in its one
    /// transaction; with the system image, those of `packages` the image
    /// lacks, from the medium's driver cache (ADR 0045).
    pub added: Vec<String>,
    /// Every package the install took from the medium's driver cache (ADR
    /// 0045): `added` and the dependencies the image lacked, once
    /// installed. Empty with pacstrap.
    pub cached: Vec<String>,
    /// The packages of the rows left for the first boot with a network
    /// (ADR 0045), each once: Arch's and `[simurvan-nonfree]`'s.
    pub later: Vec<String>,
    /// The applied rows' kernel arguments.
    pub cmdline: Vec<String>,
    /// The kernel command line written into the boot entry, once written.
    pub kernel_cmdline: Option<String>,
    /// The applied rows' module lines.
    pub modprobe: Vec<String>,
    /// [`MODPROBE`]'s text as written, once written.
    pub modprobe_file: Option<String>,
    /// The applied rows' services.
    pub services: Vec<String>,
    /// The services the new system has enabled.
    pub enabled: Vec<String>,
    /// Each time the hardware part fell back, and why. Empty: it did not.
    pub fallback: Vec<String>,
}

/// The SHA-256 of `text`, as hex.
fn sha256(text: &str) -> String {
    Sha256::digest(text.as_bytes())
        .iter()
        .fold(String::with_capacity(64), |mut s, b| {
            let _ = write!(s, "{b:02x}");
            s
        })
}

fn sorted(it: impl IntoIterator<Item = String>) -> Vec<String> {
    it.into_iter()
        .collect::<BTreeSet<_>>()
        .into_iter()
        .collect()
}

impl Decision {
    fn empty(arch: &str, source: Source, plan: Plan) -> Self {
        Self {
            format: FORMAT,
            table_sha256: sha256(TABLE),
            simurvan_version: env!("CARGO_PKG_VERSION").to_owned(),
            arch: arch.to_owned(),
            source,
            plan,
            rows: Vec::new(),
            packages: Vec::new(),
            nonfree: Vec::new(),
            nonfree_repo: None,
            added: Vec::new(),
            cached: Vec::new(),
            later: Vec::new(),
            cmdline: Vec::new(),
            kernel_cmdline: None,
            modprobe: Vec::new(),
            modprobe_file: None,
            services: Vec::new(),
            enabled: Vec::new(),
            fallback: Vec::new(),
        }
    }

    /// Row by row, what of `plan` this install applies. `base` is the base
    /// set (what is installed anyway); `check` answers for the packages of
    /// one row that are not in it ([`Checks`]). A row is asked about once,
    /// and only when it has such packages.
    pub fn decide(
        table: &Table,
        plan: Plan,
        arch: &str,
        source: Source,
        base: &[String],
        check: &mut Checks<'_>,
    ) -> Self {
        let mut d = Self::empty(arch, source, plan);
        for f in &d.plan.fired {
            let Some(r) = table.rows.iter().find(|r| r.id == f.row) else {
                // Never for the embedded table: the plan came from it.
                d.rows.push(RowOutcome {
                    row: f.row.clone(),
                    reason: f.reason.clone(),
                    because: f.because.clone(),
                    status: PENDING,
                    why: Some("the row is not in this table".into()),
                    later: false,
                    packages: Vec::new(),
                    simurvan: Vec::new(),
                    nonfree: Vec::new(),
                    cmdline: Vec::new(),
                    modprobe: Vec::new(),
                    services: Vec::new(),
                    dkms: Vec::new(),
                });
                continue;
            };
            let mut o = outcome(r, &f.because);
            let missing: Vec<String> = r
                .packages
                .iter()
                .filter(|p| !base.contains(p))
                .cloned()
                .collect();
            if !r.simurvan.is_empty() {
                o.pend(simurvan_pending(r));
            } else if !r.nonfree.is_empty() {
                // Whatever kept it (no network, no build for this linux
                // yet, the image): the first boot with a network tries.
                if let Err(why) = (check.nonfree)(&missing, &r.nonfree) {
                    o.pend_later(stays_on_nouveau(r, why));
                }
            } else if !missing.is_empty()
                && let Err(why) = (check.arch)(&missing)
            {
                // With the image, what the driver cache lacks comes from
                // the snapshot on the first boot with a network (ADR 0045);
                // with pacstrap, pacman itself refused the row.
                match source {
                    Source::Image | Source::Rebuilt => o.pend_later(stays_on_nouveau(r, why)),
                    Source::Pacstrap => o.pend(why),
                }
            }
            d.rows.push(o);
        }
        d.wait_with_the_driver(table);
        d.recompute(base);
        d
    }

    /// A row that fired on a device a row of an exclusive group (the
    /// machine's one NVIDIA driver) also fired on builds on that driver:
    /// `nvidia-hybrid`'s `nvidia-prime` needs the driver's user space
    /// (`nvidia-utils`, which the 580 row's `nvidia-580xx-utils`
    /// provides). Installed while the driver waits, it would bring Arch's
    /// `nvidia-utils`, which the 580 driver's user space conflicts with:
    /// so it waits with the driver, for the same time.
    fn wait_with_the_driver(&mut self, table: &Table) {
        let exclusive = |row: &str| {
            table.rows.iter().any(|r| {
                r.id == row
                    && r.group
                        .as_ref()
                        .is_some_and(|g| table.exclusive.contains(g))
            })
        };
        let devices = |o: &RowOutcome| -> Vec<String> {
            o.because
                .iter()
                .filter(|b| b.starts_with("pci "))
                .cloned()
                .collect()
        };
        let waiting: Vec<(String, Vec<String>, bool)> = self
            .rows
            .iter()
            .filter(|o| !o.applied() && exclusive(&o.row))
            .map(|o| (o.row.clone(), devices(o), o.later))
            .collect();
        for o in &mut self.rows {
            if !o.applied() || exclusive(&o.row) {
                continue;
            }
            let mine = devices(o);
            let Some((driver, _, later)) = waiting
                .iter()
                .find(|(_, theirs, _)| theirs.iter().any(|d| mine.contains(d)))
            else {
                continue;
            };
            let why = format!("it waits for {driver}, the driver of the same GPU");
            if *later {
                o.pend_later(why);
            } else {
                o.pend(why);
            }
        }
    }

    /// The decision when the plan could not be made at all: nothing of the
    /// hardware is applied, the base set is installed.
    pub fn unavailable(arch: &str, source: Source, why: &str) -> Self {
        let mut d = Self::empty(arch, source, Plan::default());
        d.fallback.push(format!("no hardware plan: {why}"));
        d
    }

    /// Every applied row becomes pending, for `why`: the base set alone.
    /// With `later` (a download or the driver cache failed, not pacman
    /// refusing the set), the rows that have packages are left for the
    /// first boot with a network (ADR 0045).
    pub fn fall_back(&mut self, why: &str, later: bool) {
        for o in &mut self.rows {
            if o.gives() {
                let why = format!("fell back to the base set: {why}");
                if later && !(o.packages.is_empty() && o.nonfree.is_empty()) {
                    o.pend_later(why);
                } else {
                    o.pend(why);
                }
            }
        }
        self.fallback.push(why.to_owned());
        self.packages.clear();
        self.nonfree.clear();
        self.added.clear();
        self.cached.clear();
        self.cmdline.clear();
        self.modprobe.clear();
        self.services.clear();
        self.later = self.later_packages();
    }

    /// The rows that needed what was added to the image (from the driver
    /// cache, ADR 0045) become pending for `why`, left for the first boot
    /// with a network; a row the image itself holds (`base`) stays
    /// applied, since nothing of it was in the failed transaction.
    pub fn fall_back_added(&mut self, why: &str, base: &[String]) {
        for o in &mut self.rows {
            if o.applied() && o.packages.iter().any(|p| !base.contains(p)) {
                o.pend_later(format!("fell back to the image: {why}"));
            }
        }
        self.fallback.push(why.to_owned());
        self.cached.clear();
        self.recompute(base);
    }

    /// The packages of the rows left for the first boot, each once.
    fn later_packages(&self) -> Vec<String> {
        sorted(
            self.rows
                .iter()
                .filter(|o| !o.applied() && o.later)
                .flat_map(|o| o.packages.iter().chain(&o.nonfree).cloned()),
        )
    }

    /// After the packages are in: an applied row with a package the new
    /// system's database does not list (`installed`) becomes pending.
    /// Pacman reporting success is not taken as proof.
    pub fn verify(&mut self, installed: &BTreeSet<String>, base: &[String]) {
        let mut demoted = false;
        for o in &mut self.rows {
            if !o.applied() {
                continue;
            }
            let gone: Vec<&str> = o
                .packages
                .iter()
                .chain(&o.nonfree)
                .filter(|p| !installed.contains(*p))
                .map(String::as_str)
                .collect();
            if !gone.is_empty() {
                o.pend_later(format!(
                    "{} not installed on the new system",
                    gone.join(", ")
                ));
                demoted = true;
            }
        }
        if demoted {
            // Only what is in the database came from the cache (audit
            // IL-04).
            self.cached.retain(|p| installed.contains(p));
            self.recompute(base);
        }
    }

    /// After the packages are in: an applied row that builds a module with
    /// DKMS (ADR 0068 decision 3) whose module is not there for an
    /// installed kernel has failed. `gaps` answers for a row's modules,
    /// read from the new system ([`simurvan_system::dkms::gaps`]). The row
    /// becomes pending with each gap in `why` (its packages stay installed:
    /// pacman put them there, and the update path's health check keeps the
    /// machine from losing a kernel's module from then on). Not `later`: the
    /// first boot with a network would only install what is installed.
    /// Returns the lines to say, one per gap, `row: what; what to do`.
    pub fn verify_modules(
        &mut self,
        gaps: &dyn Fn(&[String]) -> Vec<simurvan_system::dkms::Gap>,
        base: &[String],
    ) -> Vec<String> {
        let mut said = Vec::new();
        for o in &mut self.rows {
            if !o.applied() || o.dkms.is_empty() {
                continue;
            }
            let found = gaps(&o.dkms);
            if found.is_empty() {
                continue;
            }
            let why = found
                .iter()
                .map(|g| format!("{}: {}", g.text(), g.action()))
                .collect::<Vec<_>>()
                .join("; ");
            said.push(format!("{}: {why}", o.row));
            o.pend(why);
        }
        if !said.is_empty() {
            self.recompute(base);
        }
        said
    }

    /// The lists of the applied rows, again.
    fn recompute(&mut self, base: &[String]) {
        let applied = || self.rows.iter().filter(|o| o.applied());
        self.packages = sorted(applied().flat_map(|o| o.packages.iter().cloned()));
        self.nonfree = sorted(applied().flat_map(|o| o.nonfree.iter().cloned()));
        self.cmdline = sorted(applied().flat_map(|o| o.cmdline.iter().cloned()));
        self.modprobe = sorted(applied().flat_map(|o| o.modprobe.iter().cloned()));
        self.services = sorted(applied().flat_map(|o| o.services.iter().cloned()));
        self.added = match self.source {
            Source::Pacstrap => self
                .packages
                .iter()
                .filter(|p| !base.contains(p))
                .chain(&self.nonfree)
                .cloned()
                .collect(),
            Source::Image => self
                .packages
                .iter()
                .filter(|p| !base.contains(p))
                .cloned()
                .collect(),
            // Made from what is installed: it added nothing.
            Source::Rebuilt => Vec::new(),
        };
        if self.added.is_empty() {
            self.cached.clear();
        }
        self.later = self.later_packages();
    }

    /// The applied rows' module lines as one file, [`MODPROBE`], under a
    /// header saying it is generated and from what; each line once, under
    /// the first row that gives it. `None` when there are none. The text
    /// is [`simurvan_system::hardware_rows::modprobe_conf`]'s, the one the
    /// update writes for a row applied after the install.
    pub fn modprobe_conf(&self) -> Option<String> {
        simurvan_system::hardware_rows::modprobe_conf(
            self.rows
                .iter()
                .filter(|o| o.applied())
                .map(|o| (o.row.as_str(), o.reason.as_str(), o.modprobe.as_slice())),
        )
    }

    /// The decision as [`RECORD`] keeps it: pretty JSON, one newline at
    /// the end.
    pub fn to_json(&self) -> String {
        let mut s = serde_json::to_string_pretty(self).unwrap_or_else(|e| {
            // Never for these types; said rather than an empty file.
            format!("{{\"format\":{FORMAT},\"error\":\"{e}\"}}")
        });
        s.push('\n');
        s
    }

    /// What this machine gets and why, in a few lines a person reads: the
    /// install's notes and the installer's *This computer* screen.
    pub fn summary(&self) -> Vec<String> {
        let mut out = Vec::new();
        for o in &self.rows {
            if !o.gives() {
                continue;
            }
            let what = gives_words(o);
            if o.applied() {
                out.push(format!("{}: {what} ({})", o.row, one_line(&o.reason)));
            } else if o.later {
                out.push(format!(
                    "{}: pending until the first boot with a network, {} ({what} installs then, on its own)",
                    o.row,
                    o.why.as_deref().unwrap_or("not applied")
                ));
            } else {
                out.push(format!(
                    "{}: pending, {} ({what} not installed)",
                    o.row,
                    o.why.as_deref().unwrap_or("not applied")
                ));
            }
        }
        if let Some(r) = self.nonfree_repo.as_ref().filter(|r| r.in_pacman_conf) {
            out.push(format!(
                "[{NONFREE_REPO}] is in the new system's pacman.conf ({}): {} get their updates from it",
                r.server,
                self.nonfree.join(", ")
            ));
        }
        if out.is_empty() && self.fallback.is_empty() {
            out.push("nothing beyond the base set: no row of the table needs anything here".into());
        }
        for f in &self.fallback {
            out.push(format!("fell back to the base set: {f}"));
        }
        out
    }
}

pub(crate) fn outcome(r: &Row, because: &[String]) -> RowOutcome {
    RowOutcome {
        row: r.id.clone(),
        reason: r.reason.clone(),
        because: because.to_vec(),
        status: APPLIED,
        why: None,
        later: false,
        packages: sorted(r.packages.iter().cloned()),
        simurvan: sorted(r.simurvan.iter().cloned()),
        nonfree: sorted(r.nonfree.iter().cloned()),
        cmdline: sorted(r.cmdline.iter().cloned()),
        modprobe: r.modprobe.clone(),
        services: sorted(r.services.iter().cloned()),
        dkms: sorted(r.dkms.iter().cloned()),
    }
}

/// Why a row with `simurvan` packages waits (ADR 0042 H2b): they are
/// built for `[simurvan]`, which is not among the install's package
/// sources (the snapshot of Arch for pacstrap, the system image), so they
/// cannot join its transaction. Never built at install either.
pub(crate) fn simurvan_pending(r: &Row) -> String {
    let mut s = format!(
        "needs {} from [simurvan], which the install does not read yet (ADR 0042 H2b)",
        r.simurvan.join(", ")
    );
    if r.group.as_deref() == Some("nvidia-driver") {
        s.push_str("; the GPU stays on the kernel's nouveau driver");
    }
    s
}

/// Why a row of the `nvidia-driver` group waits, with what the GPU
/// runs on meanwhile.
pub(crate) fn stays_on_nouveau(r: &Row, why: String) -> String {
    if r.group.as_deref() == Some("nvidia-driver") {
        format!("{why}; the GPU stays on the kernel's nouveau driver")
    } else {
        why
    }
}

/// Why a row's `nonfree` packages cannot come with an install from the
/// system image (ADR 0043): it downloads nothing, and the image holds only
/// free software.
pub fn nonfree_not_in_image(nonfree: &[String]) -> String {
    format!(
        "{} come from [{NONFREE_REPO}], and an install from the system image downloads nothing",
        nonfree.join(", ")
    )
}

/// What a row gives, its lists as [`RECORD`] keeps them, said in words:
/// `intel-media-driver, vulkan-intel; kernel nvidia_drm.modeset=1; service
/// thermald.service`; packages of `[simurvan-nonfree]` say so. The install's
/// notes and doctor's `hardware` check (ADR 0068) say a row the same way.
#[derive(Debug, Clone, Copy, Default)]
pub struct Gives<'a> {
    pub packages: &'a [String],
    pub simurvan: &'a [String],
    pub nonfree: &'a [String],
    pub cmdline: &'a [String],
    pub modprobe: &'a [String],
    pub services: &'a [String],
}

impl Gives<'_> {
    /// The words; empty when the row gives nothing.
    pub fn words(&self) -> String {
        let mut parts = Vec::new();
        let all: Vec<&str> = self
            .packages
            .iter()
            .chain(self.simurvan)
            .map(String::as_str)
            .collect();
        if !all.is_empty() {
            parts.push(all.join(", "));
        }
        if !self.nonfree.is_empty() {
            parts.push(format!("{} from [{NONFREE_REPO}]", self.nonfree.join(", ")));
        }
        if !self.cmdline.is_empty() {
            parts.push(format!("kernel {}", self.cmdline.join(" ")));
        }
        if !self.modprobe.is_empty() {
            parts.push(format!("modprobe {}", self.modprobe.join(", ")));
        }
        if !self.services.is_empty() {
            parts.push(format!("service {}", self.services.join(" ")));
        }
        parts.join("; ")
    }
}

fn gives_words(o: &RowOutcome) -> String {
    Gives {
        packages: &o.packages,
        simurvan: &o.simurvan,
        nonfree: &o.nonfree,
        cmdline: &o.cmdline,
        modprobe: &o.modprobe,
        services: &o.services,
    }
    .words()
}

fn one_line(s: &str) -> String {
    s.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// The key of a kernel argument: `nvidia_drm.modeset` of
/// `nvidia_drm.modeset=1`, `quiet` of `quiet`.
fn key(arg: &str) -> &str {
    arg.split_once('=').map_or(arg, |(k, _)| k)
}

/// What [`merge_cmdline`] made of the plan's kernel arguments.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct MergedCmdline {
    /// The installer's line with every argument that could be added.
    pub line: String,
    /// Each argument left out, with why (a key already given another
    /// value, or a word that is not one argument). Empty: all were added.
    pub refused: Vec<String>,
}

/// `base` with `extra` appended. An argument already there is not
/// repeated. One whose key is already there with another value, or given
/// two values by `extra` itself, is left out and named in
/// [`MergedCmdline::refused`] (as `Table::problems` refuses it in the
/// table); every other argument is still added, so one row's conflict
/// never costs another row its arguments (audit IC-13). A key the kernel
/// or kmod reads at every occurrence
/// ([`simurvan_system::hardware_rows::REPEATABLE_KERNEL_ARGS`], such as
/// `modprobe.blacklist`) takes each value.
pub fn merge_cmdline(base: &str, extra: &[String]) -> MergedCmdline {
    let mut words: Vec<String> = base.split_whitespace().map(str::to_owned).collect();
    let mut refused = Vec::new();
    for a in extra {
        if a.is_empty() || a.chars().any(char::is_whitespace) {
            refused.push(format!("not one kernel argument: {a:?}"));
            continue;
        }
        if words.iter().any(|w| w == a) {
            continue;
        }
        if simurvan_system::hardware_rows::repeatable_kernel_arg(key(a)) {
            words.push(a.clone());
            continue;
        }
        match words.iter().find(|w| key(w) == key(a)) {
            Some(w) => refused.push(format!("{} is {w} already, not {a}", key(a))),
            None => words.push(a.clone()),
        }
    }
    MergedCmdline {
        line: words.join(" "),
        refused,
    }
}

/// The base set plus the plan's packages: what pacstrap installs, the base
/// set first and as it was, then each added package once.
pub fn pacstrap_list(base: &[String], d: &Decision) -> Vec<String> {
    let mut out = base.to_vec();
    for p in &d.added {
        if !out.contains(p) {
            out.push(p.clone());
        }
    }
    out
}

/// The names of the packages installed under `root`, from pacman's local
/// database (`%NAME%` of each `desc`).
pub fn installed_names(root: &Path) -> BTreeSet<String> {
    simurvan_system::hardware_rows::installed_names(root)
}

/// Why a package is not on the system image (ADR 0027: an install from the
/// image downloads nothing).
pub fn not_in_image(missing: &[String]) -> String {
    format!(
        "{} not in the system image on this medium, and an install from the image downloads nothing",
        missing.join(", ")
    )
}

/// Why a package comes on the first boot (ADR 0045): the image does not
/// hold it, nor the medium's driver cache (`lacking`: what the cache
/// lacks of the row's closure, or why the cache cannot be used).
pub fn not_in_cache(missing: &[String], lacking: &str) -> String {
    format!(
        "{} not in this medium's driver cache ({lacking})",
        missing.join(", ")
    )
}

/// What the installer shows before the install: the decision with the
/// availability it can know without touching anything. With the system
/// image, a package counts as there when the base set names it (the image
/// is built from that list) or the medium's driver cache has it and what it
/// needs (`cache`, ADR 0045), and a `[simurvan-nonfree]` package never does
/// (the first boot with a network brings what does not); without, every
/// package of the snapshot and of `[simurvan-nonfree]` counts (the install
/// checks them against both, and says why a row waits).
pub fn preview(
    table: &Table,
    plan: Plan,
    arch: &str,
    image: bool,
    base: &[String],
    cache: Option<&crate::driver_cache::Index>,
) -> Decision {
    if image {
        Decision::decide(
            table,
            plan,
            arch,
            Source::Image,
            base,
            &mut Checks {
                arch: &mut |m| match cache {
                    Some(c) => c
                        .files_for(m)
                        .map(|_| ())
                        .map_err(|lack| not_in_cache(m, &format!("it lacks {}", lack.join(", ")))),
                    None => Err(not_in_cache(m, "this medium has none")),
                },
                nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
            },
        )
    } else {
        Decision::decide(
            table,
            plan,
            arch,
            Source::Pacstrap,
            base,
            &mut Checks {
                arch: &mut |_| Ok(()),
                nonfree: &mut |_, _| Ok(()),
            },
        )
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::hardware_plan::plan;

    fn table() -> Table {
        Table::embedded().unwrap_or(Table {
            version: 0,
            exclusive: Vec::new(),
            rows: Vec::new(),
        })
    }

    fn plan_of(fixture: &str) -> Plan {
        let t = tempfile::tempdir().expect("temp dir");
        let built = crate::fake::machine(t.path(), &crate::fake::fixture(fixture));
        assert!(built.is_ok(), "{built:?}");
        plan(t.path(), "x86_64").unwrap_or_default()
    }

    /// The real base set, as the installer reads it.
    fn base() -> Vec<String> {
        crate::steps::package_list(
            simurvan_system::Arch::X86_64,
            include_str!("../../../installer/packages/base.txt"),
        )
    }

    fn pacstrap(fixture: &str) -> Decision {
        Decision::decide(
            &table(),
            plan_of(fixture),
            "x86_64",
            Source::Pacstrap,
            &base(),
            &mut Checks {
                arch: &mut |_| Ok(()),
                nonfree: &mut |_, _| Ok(()),
            },
        )
    }

    /// A Pascal desktop whose `[simurvan-nonfree]` check refuses with
    /// `refused`, or takes it.
    fn pascal_with(refused: Option<&str>) -> Decision {
        Decision::decide(
            &table(),
            plan_of("desktop-nvidia-pascal.txt"),
            "x86_64",
            Source::Pacstrap,
            &base(),
            &mut Checks {
                arch: &mut |_| Ok(()),
                nonfree: &mut |_, _| refused.map_or(Ok(()), |e| Err(e.to_owned())),
            },
        )
    }

    fn strs(v: &[String]) -> Vec<&str> {
        v.iter().map(String::as_str).collect()
    }

    fn status(d: &Decision) -> Vec<(&str, &str)> {
        d.rows.iter().map(|o| (o.row.as_str(), o.status)).collect()
    }

    #[test]
    fn intel_laptop_with_nvidia_turing_gets_both_drivers_in_one_transaction() {
        let d = pacstrap("laptop-intel-nvidia-turing.txt");
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "applied"),
                ("intel-gpu-gen8-to-gen11", "applied"),
                ("nvidia-turing-and-newer", "applied"),
                ("nvidia-hybrid", "applied"),
            ]
        );
        assert_eq!(
            strs(&d.packages),
            [
                "intel-media-driver",
                "intel-ucode",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "thermald",
                "vulkan-intel"
            ]
        );
        // intel-ucode is in the base set already: not added twice.
        assert_eq!(
            strs(&d.added),
            [
                "intel-media-driver",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "thermald",
                "vulkan-intel"
            ]
        );
        let list = pacstrap_list(&base(), &d);
        assert_eq!(list.len(), base().len() + 7);
        assert_eq!(
            &list[..base().len()],
            &base()[..],
            "the base set first, as it was"
        );
        assert_eq!(
            strs(&d.cmdline),
            ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"]
        );
        assert_eq!(strs(&d.services), ["thermald.service"]);
        assert!(d.modprobe_conf().is_none(), "no row gives module lines");
        assert_eq!(d.fallback, Vec::<String>::new());
        assert_eq!(
            d.summary(),
            [
                "intel-microcode: intel-ucode (Intel's CPU microcode updates, loaded by the boot loader before the kernel)",
                "intel-thermald: thermald; service thermald.service (Intel laptops: thermald follows the firmware's thermal tables (DPTF) so the CPU is cooled by the firmware's rules instead of hitting its hard limit and throttling)",
                "intel-gpu-gen8-to-gen11: intel-media-driver, vulkan-intel (an Intel GPU from Gen8 (Broadwell) to Gen11 (Ice Lake, Jasper Lake): Vulkan through Mesa (vulkan-intel), video decoding through intel-media-driver; Intel's VPL runtime starts at Gen12)",
                "nvidia-turing-and-newer: libva-nvidia-driver, nvidia-open, nvidia-utils; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1 (an NVIDIA GPU from Turing on (device id 0x1e00 and up): NVIDIA's open kernel modules (nvidia-open, built for Arch's linux) and its user space (nvidia-utils); kernel modesetting and the framebuffer console through nvidia_drm; video decoding through VA-API on NVDEC (libva-nvidia-driver))",
                "nvidia-hybrid: nvidia-prime (an NVIDIA GPU beside an Intel or AMD one: the desktop stays on the integrated GPU, and prime-run starts a program on the NVIDIA GPU)",
            ]
        );
    }

    #[test]
    fn pascal_gets_its_driver_from_simurvan_nonfree_in_the_one_transaction() {
        let d = pacstrap("desktop-nvidia-pascal.txt");
        assert_eq!(
            status(&d),
            [
                ("amd-microcode", "applied"),
                ("nvidia-maxwell-pascal-volta", "applied")
            ]
        );
        assert_eq!(strs(&d.packages), ["amd-ucode", "libva-nvidia-driver"]);
        assert_eq!(strs(&d.nonfree), ["nvidia-580xx", "nvidia-580xx-utils"]);
        // amd-ucode is in the base set; the driver joins the transaction,
        // its Arch package (VA-API, ADR 0047) first.
        assert_eq!(
            strs(&d.added),
            ["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]
        );
        let list = pacstrap_list(&base(), &d);
        assert_eq!(
            &list[base().len()..],
            ["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]
        );
        assert_eq!(
            strs(&d.cmdline),
            ["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"]
        );
        // NVIDIA's own modules: its suspend services (ADR 0047).
        assert_eq!(
            strs(&d.services),
            [
                "nvidia-hibernate.service",
                "nvidia-resume.service",
                "nvidia-suspend.service"
            ]
        );
        assert!(d.summary()[1].starts_with(
            "nvidia-maxwell-pascal-volta: libva-nvidia-driver; nvidia-580xx, nvidia-580xx-utils from [simurvan-nonfree]; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1; service nvidia-hibernate.service nvidia-resume.service nvidia-suspend.service ("
        ), "{:?}", d.summary());
        assert!(d.nonfree_repo.is_none(), "set by the install, once read");
    }

    #[test]
    fn pascal_waits_with_the_reason_when_simurvan_nonfree_cannot_give_it() {
        let d = pascal_with(Some(
            "no build for this install's linux in [simurvan-nonfree] yet",
        ));
        assert_eq!(d.rows[1].status, "pending");
        assert_eq!(
            d.rows[1].why.as_deref(),
            Some(
                "no build for this install's linux in [simurvan-nonfree] yet; the GPU stays on the kernel's nouveau driver"
            )
        );
        // Nothing of the row: no NVIDIA argument for a driver that is not
        // there, nothing added to the transaction.
        assert_eq!(strs(&d.packages), ["amd-ucode"]);
        assert!(d.nonfree.is_empty() && d.added.is_empty() && d.cmdline.is_empty());
        assert!(d.modprobe_conf().is_none() && d.services.is_empty());
        assert!(d.summary()[1].starts_with(
            "nvidia-maxwell-pascal-volta: pending until the first boot with a network, no build for this install's linux"
        ));
        assert!(d.summary()[1].ends_with(
            "(libva-nvidia-driver; nvidia-580xx, nvidia-580xx-utils from [simurvan-nonfree]; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1; service nvidia-hibernate.service nvidia-resume.service nvidia-suspend.service installs then, on its own)"
        ), "{:?}", d.summary());
    }

    #[test]
    fn a_hybrid_laptop_s_prime_run_waits_with_its_nvidia_driver() {
        // nvidia-prime needs NVIDIA's user space (nvidia-utils), which the
        // 580 row's nvidia-580xx-utils provides. Installed while the 580
        // row waits, it would pull Arch's nvidia-utils, which conflicts
        // with nvidia-580xx-utils, and the driver could never come later.
        let laptop = |refused: Option<&str>| {
            Decision::decide(
                &table(),
                plan_of("laptop-intel-nvidia-pascal.txt"),
                "x86_64",
                Source::Pacstrap,
                &base(),
                &mut Checks {
                    arch: &mut |_| Ok(()),
                    nonfree: &mut |_, _| refused.map_or(Ok(()), |e| Err(e.to_owned())),
                },
            )
        };
        let d = laptop(None);
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "applied"),
                ("intel-gpu-gen8-to-gen11", "applied"),
                ("nvidia-maxwell-pascal-volta", "applied"),
                ("nvidia-hybrid", "applied"),
            ]
        );
        // One transaction: nvidia-prime's nvidia-utils is the 580 one.
        assert!(d.added.iter().any(|p| p == "nvidia-prime"), "{:?}", d.added);
        assert!(
            d.added.iter().any(|p| p == "nvidia-580xx-utils"),
            "{:?}",
            d.added
        );
        assert!(
            !d.added.iter().any(|p| p == "nvidia-utils"),
            "{:?}",
            d.added
        );
        let d = laptop(Some(
            "no build for this install's linux in [simurvan-nonfree] yet",
        ));
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "applied"),
                ("intel-gpu-gen8-to-gen11", "applied"),
                ("nvidia-maxwell-pascal-volta", "pending"),
                ("nvidia-hybrid", "pending"),
            ]
        );
        assert!(d.rows[4].later, "{:?}", d.rows[4]);
        assert_eq!(
            d.rows[4].why.as_deref(),
            Some("it waits for nvidia-maxwell-pascal-volta, the driver of the same GPU")
        );
        assert!(
            !d.packages.iter().any(|p| p == "nvidia-prime"),
            "{:?}",
            d.packages
        );
        // Both come at the first boot with a network, in one transaction.
        assert_eq!(
            strs(&d.later),
            [
                "libva-nvidia-driver",
                "nvidia-580xx",
                "nvidia-580xx-utils",
                "nvidia-prime"
            ]
        );
    }

    #[test]
    fn a_nonfree_row_is_checked_by_the_nonfree_check_only_with_its_own_packages() {
        let mut arch_asked: Vec<Vec<String>> = Vec::new();
        let mut nf_asked: Vec<(Vec<String>, Vec<String>)> = Vec::new();
        let d = Decision::decide(
            &table(),
            plan_of("desktop-nvidia-pascal.txt"),
            "x86_64",
            Source::Pacstrap,
            &base(),
            &mut Checks {
                arch: &mut |m| {
                    arch_asked.push(m.to_vec());
                    Ok(())
                },
                nonfree: &mut |m, nf| {
                    nf_asked.push((m.to_vec(), nf.to_vec()));
                    Ok(())
                },
            },
        );
        assert_eq!(d.rows[1].status, "applied");
        assert!(
            !arch_asked.iter().flatten().any(|p| p.starts_with("nvidia")),
            "{arch_asked:?}"
        );
        // The row's Arch package the base set lacks (VA-API, ADR 0047) is
        // resolved with its nonfree ones, in the one check.
        assert_eq!(
            nf_asked,
            [(
                vec!["libva-nvidia-driver".to_owned()],
                vec!["nvidia-580xx".to_owned(), "nvidia-580xx-utils".to_owned()]
            )]
        );
    }

    #[test]
    fn with_the_system_image_a_nonfree_row_waits_and_says_why() {
        let p = preview(
            &table(),
            plan_of("desktop-nvidia-pascal.txt"),
            "x86_64",
            true,
            &base(),
            None,
        );
        assert_eq!(p.rows[1].status, "pending");
        // ADR 0045: the first boot with a network brings it.
        assert!(p.rows[1].later);
        assert_eq!(
            strs(&p.later),
            ["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]
        );
        assert_eq!(
            p.rows[1].why.as_deref(),
            Some(
                "nvidia-580xx, nvidia-580xx-utils come from [simurvan-nonfree], and an install from the system image downloads nothing; the GPU stays on the kernel's nouveau driver"
            )
        );
        assert!(p.added.is_empty() && p.nonfree.is_empty() && p.cmdline.is_empty());
        // Without the image, the preview takes it (the install checks it).
        let p = preview(
            &table(),
            plan_of("desktop-nvidia-pascal.txt"),
            "x86_64",
            false,
            &base(),
            None,
        );
        assert_eq!(p.rows[1].status, "applied");
        assert!(!p.rows[1].later && p.later.is_empty());
    }

    #[test]
    fn a_simurvan_row_is_never_offered_to_pacman_nor_the_image() {
        // A row naming a package of [simurvan] (built, not read by the
        // install yet; ADR 0042 H2b) waits, however available everything is.
        let t = Table::parse(
            r#"
version = 1
[[row]]
id = "own"
reason = "r"
source = ["s"]
simurvan = ["hyprland"]
packages = ["mesa"]
[[row.when]]
[row.when.usb]
vendor = 0x046d
"#,
        );
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let m = crate::hardware_plan::Facts {
            usb: vec![(0x046d, 0xc52b)],
            ..crate::hardware_plan::Facts::default()
        };
        let asked = std::cell::Cell::new(0);
        for source in [Source::Pacstrap, Source::Image] {
            let d = Decision::decide(
                &t,
                crate::hardware_plan::plan_for(&t, &m),
                "x86_64",
                source,
                &[],
                &mut Checks {
                    arch: &mut |_| {
                        asked.set(asked.get() + 1);
                        Ok(())
                    },
                    nonfree: &mut |_, _| {
                        asked.set(asked.get() + 1);
                        Ok(())
                    },
                },
            );
            assert_eq!(d.rows[0].status, "pending", "{source:?}");
            assert_eq!(
                d.rows[0].why.as_deref(),
                Some(
                    "needs hyprland from [simurvan], which the install does not read yet (ADR 0042 H2b)"
                )
            );
            assert!(d.packages.is_empty() && d.added.is_empty());
        }
        assert_eq!(asked.get(), 0);
    }

    #[test]
    fn a_nonfree_package_missing_after_the_transaction_demotes_its_row() {
        let mut d = pacstrap("desktop-nvidia-pascal.txt");
        let mut installed: BTreeSet<String> = base().into_iter().collect();
        installed.insert("nvidia-580xx-utils".into());
        installed.insert("libva-nvidia-driver".into());
        d.verify(&installed, &base());
        assert_eq!(d.rows[1].status, "pending");
        assert_eq!(
            d.rows[1].why.as_deref(),
            Some("nvidia-580xx not installed on the new system")
        );
        assert!(d.rows[1].later);
        assert_eq!(
            strs(&d.later),
            ["libva-nvidia-driver", "nvidia-580xx", "nvidia-580xx-utils"]
        );
        // The row is demoted whole: none of its services for a driver that
        // is not there (ADR 0047).
        assert!(d.nonfree.is_empty() && d.cmdline.is_empty() && d.services.is_empty());
    }

    #[test]
    fn the_summary_says_when_simurvan_nonfree_went_into_pacman_conf() {
        let mut d = pacstrap("desktop-nvidia-pascal.txt");
        d.nonfree_repo = Some(NonfreeRepo {
            server: "https://example.invalid/testing-nonfree".into(),
            linux: Some("7.3.6.arch1-1".into()),
            in_pacman_conf: true,
        });
        assert_eq!(
            d.summary().last().map(String::as_str),
            Some(
                "[simurvan-nonfree] is in the new system's pacman.conf (https://example.invalid/testing-nonfree): nvidia-580xx, nvidia-580xx-utils get their updates from it"
            )
        );
        let v: serde_json::Value = serde_json::from_str(&d.to_json()).unwrap_or_default();
        assert_eq!(v["format"], FORMAT);
        assert_eq!(v["nonfree"][0], "nvidia-580xx");
        assert_eq!(v["nonfree_repo"]["linux"], "7.3.6.arch1-1");
        assert_eq!(v["nonfree_repo"]["in_pacman_conf"], true);
        assert_eq!(v["rows"][1]["nonfree"][1], "nvidia-580xx-utils");
        assert_eq!(v["plan"]["nonfree"][0], "nvidia-580xx");
    }

    #[test]
    fn a_qemu_virtio_machine_gets_nothing_beyond_the_base_set() {
        for f in ["qemu-virtio-gpu.txt", "qemu-q35-ovmf.txt"] {
            let d = pacstrap(f);
            assert!(d.packages.is_empty(), "{f}: {:?}", d.packages);
            assert!(d.added.is_empty() && d.cmdline.is_empty() && d.services.is_empty());
            assert_eq!(
                d.summary(),
                ["nothing beyond the base set: no row of the table needs anything here"]
            );
            assert_eq!(pacstrap_list(&base(), &d), base());
        }
    }

    #[test]
    fn with_the_system_image_only_what_it_holds_is_applied() {
        let installed: BTreeSet<String> = base().into_iter().collect();
        let d = Decision::decide(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            Source::Image,
            &base(),
            &mut Checks {
                arch: &mut |m| {
                    if m.iter().all(|p| installed.contains(p)) {
                        Ok(())
                    } else {
                        Err(not_in_image(m))
                    }
                },
                nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
            },
        );
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "pending"),
                ("intel-gpu-gen8-to-gen11", "pending"),
                ("nvidia-turing-and-newer", "pending"),
                ("nvidia-hybrid", "pending"),
            ]
        );
        assert_eq!(
            d.rows[3].why.as_deref(),
            Some(
                "libva-nvidia-driver, nvidia-open, nvidia-utils not in the system image on this medium, and an install from the image downloads nothing; the GPU stays on the kernel's nouveau driver"
            )
        );
        // Each waiting row is left for the first boot (ADR 0045).
        assert!(d.rows.iter().skip(1).all(|o| o.later));
        assert_eq!(strs(&d.packages), ["intel-ucode"]);
        assert_eq!(
            d.added,
            Vec::<String>::new(),
            "nothing is added to a transaction"
        );
        assert!(d.cmdline.is_empty() && d.services.is_empty());
        // The preview says the same before the install.
        let p = preview(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            true,
            &base(),
            None,
        );
        assert_eq!(status(&p), status(&d));
    }

    /// The driver cache of an ISO built by `iso/driver-cache.sh` with
    /// `iso/driver-cache.conf` (ADR 0045): every package the table names
    /// but those left out, each needing itself (a dependency the image
    /// lacks would be listed beside it).
    fn cache_index() -> crate::driver_cache::Index {
        let leave_out = crate::driver_cache::leave_out();
        let mut ix = crate::driver_cache::Index {
            snapshot: "2026/11/29".into(),
            ..Default::default()
        };
        for p in table().arch_packages("x86_64") {
            if leave_out.contains(&p) || base().contains(&p) {
                continue;
            }
            ix.files
                .insert(p.clone(), format!("{p}-1-1-x86_64.pkg.tar.zst"));
            ix.needs.insert(p.clone(), vec![p.clone()]);
        }
        ix
    }

    #[test]
    fn with_the_driver_cache_an_offline_install_gets_all_but_what_it_leaves_out() {
        let ix = cache_index();
        let d = Decision::decide(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            Source::Image,
            &base(),
            &mut Checks {
                arch: &mut |m| {
                    ix.files_for(m)
                        .map(|_| ())
                        .map_err(|l| not_in_cache(m, &format!("it lacks {}", l.join(", "))))
                },
                nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
            },
        );
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "applied"),
                ("intel-gpu-gen8-to-gen11", "applied"),
                ("nvidia-turing-and-newer", "pending"),
                ("nvidia-hybrid", "pending"),
            ]
        );
        assert_eq!(
            d.rows[3].why.as_deref(),
            Some(
                "libva-nvidia-driver, nvidia-open, nvidia-utils not in this medium's driver cache (it lacks libva-nvidia-driver, nvidia-open, nvidia-utils); the GPU stays on the kernel's nouveau driver"
            )
        );
        // nvidia-prime needs nvidia-utils, so the cache leaves it out too
        // (iso/driver-cache.conf) and the hybrid row waits with NVIDIA's.
        assert!(d.rows[3].later && d.rows[4].later && !d.rows[2].later);
        // What the image lacks comes from the cache; NVIDIA's driver, its
        // prime-run and its arguments wait for the first boot.
        assert_eq!(
            strs(&d.added),
            ["intel-media-driver", "thermald", "vulkan-intel"]
        );
        assert_eq!(
            strs(&d.later),
            [
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils"
            ]
        );
        assert_eq!(d.cmdline, Vec::<String>::new());
        assert_eq!(strs(&d.services), ["thermald.service"]);
        assert!(
            d.summary().iter().any(|l| l.starts_with(
                "nvidia-turing-and-newer: pending until the first boot with a network, libva-nvidia-driver, nvidia-open, nvidia-utils not in this medium's driver cache"
            ) && l.ends_with("(libva-nvidia-driver, nvidia-open, nvidia-utils; kernel nvidia_drm.fbdev=1 nvidia_drm.modeset=1 installs then, on its own)")),
            "{:?}",
            d.summary()
        );
        // The preview reads the same cache and says the same.
        let p = preview(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            true,
            &base(),
            Some(&ix),
        );
        assert_eq!(status(&p), status(&d));
        assert_eq!(p.later, d.later);
    }

    /// The `broadcom-wl` row of a decision (ADR 0068 decision 3).
    fn wl_row(d: &Decision) -> RowOutcome {
        let o = d.rows.iter().find(|o| o.row == "broadcom-wl").cloned();
        assert!(o.is_some(), "{:?}", status(d));
        o.unwrap_or_else(|| outcome(&table().rows[0], &[]))
    }

    #[test]
    fn broadcom_wl_waits_for_the_first_network_on_an_offline_install() {
        // ADR 0073 decision 1: the driver cache leaves broadcom-wl-dkms,
        // dkms and linux-headers out; the row waits for a network, whole.
        let ix = cache_index();
        let d = Decision::decide(
            &table(),
            plan_of("laptop-intel-broadcom-wl.txt"),
            "x86_64",
            Source::Image,
            &base(),
            &mut Checks {
                arch: &mut |m| {
                    ix.files_for(m)
                        .map(|_| ())
                        .map_err(|l| not_in_cache(m, &format!("it lacks {}", l.join(", "))))
                },
                nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
            },
        );
        let o = wl_row(&d);
        assert_eq!((o.status, o.later), (PENDING, true));
        assert_eq!(
            o.why.as_deref(),
            Some(
                "broadcom-wl-dkms, dkms, linux-headers not in this medium's driver cache (it lacks broadcom-wl-dkms, dkms, linux-headers)"
            )
        );
        assert_eq!(
            strs(&o.packages),
            ["broadcom-wl-dkms", "dkms", "linux-headers"]
        );
        assert_eq!(strs(&o.dkms), ["wl"]);
        assert_eq!(o.because, ["pci 0000:02:00.0 [14e4:4365]"]);
        assert_eq!(
            strs(&d.later),
            ["broadcom-wl-dkms", "dkms", "linux-headers"]
        );
        assert!(
            !d.packages
                .iter()
                .any(|p| p.contains("dkms") || p == "linux-headers")
        );
        // The record says what builds on the machine, for doctor and the
        // update's health check.
        let v: serde_json::Value = serde_json::from_str(&d.to_json()).unwrap_or_default();
        let row = v["rows"]
            .as_array()
            .and_then(|r| r.iter().find(|r| r["row"] == "broadcom-wl").cloned())
            .unwrap_or_default();
        assert_eq!(row["dkms"], serde_json::json!(["wl"]));
        assert_eq!(row["later"], true);
    }

    fn gap(cause: simurvan_system::dkms::Cause) -> simurvan_system::dkms::Gap {
        simurvan_system::dkms::Gap {
            module: "wl".into(),
            kernel: simurvan_system::dkms::Kernel {
                pkgbase: "linux".into(),
                release: "7.3.6-arch1-1".into(),
            },
            cause,
        }
    }

    #[test]
    fn a_wl_that_did_not_build_in_the_install_leaves_its_row_waiting_with_why() {
        // ADR 0068 decisions 1 and 3: online, the packages go in and DKMS
        // builds wl in the transaction; a module missing for a kernel is
        // said, the row pending with the kernel and why, not `later` (the
        // first boot with a network would install nothing new).
        let mut d = pacstrap("laptop-intel-broadcom-wl.txt");
        assert_eq!((wl_row(&d).status, wl_row(&d).later), (APPLIED, false));
        let asked = std::cell::RefCell::new(Vec::new());
        // Built for every kernel: nothing said, nothing changed.
        let before = d.clone();
        let said = d.verify_modules(
            &|m: &[String]| {
                asked.borrow_mut().push(m.to_vec());
                Vec::new()
            },
            &base(),
        );
        assert!(said.is_empty() && d == before, "{said:?}");
        assert_eq!(*asked.borrow(), [vec!["wl".to_owned()]]);
        // Not built: headers missing, and a build that failed.
        let said = d.verify_modules(
            &|_| {
                vec![
                    gap(simurvan_system::dkms::Cause::NoHeaders),
                    gap(simurvan_system::dkms::Cause::NotBuilt {
                        log: Some("/var/lib/dkms/broadcom-wl/6.30.223.271/build/make.log".into()),
                    }),
                ]
            },
            &base(),
        );
        let why = "the wl module is not built for linux 7.3.6-arch1-1: its headers (linux-headers) are not installed: sudo simurvan update --add linux-headers: DKMS builds wl for it in that update; \
                   the wl module did not build for linux 7.3.6-arch1-1 (DKMS); its build log is /var/lib/dkms/broadcom-wl/6.30.223.271/build/make.log: nothing to type: every Simurvan update builds wl again, and one that brings a version of it that builds for this kernel fixes it";
        assert_eq!(said, [format!("broadcom-wl: {why}")]);
        let o = wl_row(&d);
        assert_eq!(
            (o.status, o.later, o.why.as_deref()),
            (PENDING, false, Some(why))
        );
        // Every other row stays as it was.
        assert!(
            d.rows
                .iter()
                .filter(|o| o.row != "broadcom-wl")
                .all(|o| o.status == APPLIED)
        );
        // A row already pending is not checked again.
        let again = d.verify_modules(
            &|_| vec![gap(simurvan_system::dkms::Cause::NoHeaders)],
            &base(),
        );
        assert_eq!(again, Vec::<String>::new());
    }

    #[test]
    fn a_failed_cache_install_demotes_only_the_rows_that_needed_it() {
        let ix = cache_index();
        let mut d = Decision::decide(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            Source::Image,
            &base(),
            &mut Checks {
                arch: &mut |m| ix.files_for(m).map(|_| ()).map_err(|l| l.join(", ")),
                nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
            },
        );
        d.fall_back_added("pacman refused", &base());
        assert_eq!(
            status(&d),
            [
                ("intel-microcode", "applied"),
                ("intel-thermald", "pending"),
                ("intel-gpu-gen8-to-gen11", "pending"),
                ("nvidia-turing-and-newer", "pending"),
                ("nvidia-hybrid", "pending"),
            ]
        );
        assert!(d.rows.iter().skip(1).all(|o| o.later));
        assert!(d.added.is_empty() && d.services.is_empty() && d.cached.is_empty());
        assert_eq!(strs(&d.packages), ["intel-ucode"]);
        assert_eq!(d.fallback, ["pacman refused"]);
    }

    #[test]
    fn a_failed_cache_or_download_leaves_the_rows_for_the_first_boot_and_a_refusal_does_not() {
        let mut d = pacstrap("laptop-intel-nvidia-turing.txt");
        d.fall_back("downloading the hardware packages failed", true);
        assert!(d.rows.iter().all(|o| o.status == "pending" && o.later));
        assert_eq!(
            strs(&d.later),
            [
                "intel-media-driver",
                "intel-ucode",
                "libva-nvidia-driver",
                "nvidia-open",
                "nvidia-prime",
                "nvidia-utils",
                "thermald",
                "vulkan-intel"
            ]
        );
        let mut d = pacstrap("laptop-intel-nvidia-turing.txt");
        d.fall_back("pacstrap failed: conflicting files", false);
        assert!(d.rows.iter().all(|o| !o.later) && d.later.is_empty());
        // pacman refusing a row is not something a network fixes.
        let r = Decision::decide(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            Source::Pacstrap,
            &base(),
            &mut Checks {
                arch: &mut |_| Err("refused by pacman: x".into()),
                nonfree: &mut |_, _| Ok(()),
            },
        );
        assert!(r.rows.iter().all(|o| !o.later));
    }

    #[test]
    fn a_row_pacman_refuses_waits_and_the_others_go_on() {
        let mut asked = Vec::new();
        let d = Decision::decide(
            &table(),
            plan_of("laptop-intel-nvidia-turing.txt"),
            "x86_64",
            Source::Pacstrap,
            &base(),
            &mut Checks {
                arch: &mut |m| {
                    asked.push(m.to_vec());
                    if m.iter().any(|p| p == "nvidia-open") {
                        Err("pacman: nvidia-open: target not found".into())
                    } else {
                        Ok(())
                    }
                },
                nonfree: &mut |_, _| Err("not asked".into()),
            },
        );
        // Each row asked once, only for what the base set lacks.
        assert_eq!(asked.len(), 4, "{asked:?}");
        assert!(!asked.iter().flatten().any(|p| p == "intel-ucode"));
        assert_eq!(d.rows[3].status, "pending");
        assert_eq!(
            d.rows[3].why.as_deref(),
            Some("pacman: nvidia-open: target not found")
        );
        assert!(
            d.cmdline.is_empty(),
            "no NVIDIA argument without the driver"
        );
        assert!(!d.added.iter().any(|p| p.starts_with("nvidia-open")));
        assert!(d.added.iter().any(|p| p == "intel-media-driver"));
    }

    #[test]
    fn falling_back_leaves_the_base_set_and_says_why() {
        let mut d = pacstrap("laptop-intel-nvidia-turing.txt");
        d.fall_back(
            "pacstrap with the hardware packages failed: conflicting files",
            false,
        );
        assert!(d.rows.iter().all(|o| o.status == "pending"));
        assert!(d.packages.is_empty() && d.added.is_empty() && d.cmdline.is_empty());
        assert!(d.services.is_empty() && d.modprobe_conf().is_none());
        assert_eq!(pacstrap_list(&base(), &d), base());
        assert_eq!(
            d.summary().last().map(String::as_str),
            Some(
                "fell back to the base set: pacstrap with the hardware packages failed: conflicting files"
            )
        );
        let none = Decision::unavailable("x86_64", Source::Image, "hardware table: broken");
        assert_eq!(
            none.summary(),
            ["fell back to the base set: no hardware plan: hardware table: broken"]
        );
    }

    #[test]
    fn a_package_missing_after_the_transaction_demotes_its_row() {
        let mut d = pacstrap("laptop-intel-nvidia-turing.txt");
        let mut installed: BTreeSet<String> = base().into_iter().collect();
        installed.extend(d.packages.iter().cloned());
        installed.remove("thermald");
        d.verify(&installed, &base());
        assert_eq!(d.rows[1].status, "pending");
        assert_eq!(
            d.rows[1].why.as_deref(),
            Some("thermald not installed on the new system")
        );
        assert_eq!(
            d.services,
            Vec::<String>::new(),
            "no service for a package not there"
        );
        assert!(!d.packages.iter().any(|p| p == "thermald"));
        assert_eq!(d.rows[3].status, "applied");
    }

    #[test]
    fn kernel_arguments_merge_once_and_conflicts_are_refused() {
        let args = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let ok = |line: &str| MergedCmdline {
            line: line.into(),
            refused: Vec::new(),
        };
        assert_eq!(
            merge_cmdline(
                "root=UUID=r rw quiet",
                &args(&["nvidia_drm.fbdev=1", "nvidia_drm.modeset=1"])
            ),
            ok("root=UUID=r rw quiet nvidia_drm.fbdev=1 nvidia_drm.modeset=1")
        );
        // Already there with the same value: not repeated.
        assert_eq!(
            merge_cmdline(
                "quiet nvidia_drm.modeset=1",
                &args(&["nvidia_drm.modeset=1"])
            ),
            ok("quiet nvidia_drm.modeset=1")
        );
        assert_eq!(
            merge_cmdline("quiet", &args(&["quiet", "quiet"])),
            ok("quiet")
        );
        assert_eq!(
            merge_cmdline(
                "quiet nvidia_drm.modeset=0",
                &args(&["nvidia_drm.modeset=1"])
            ),
            MergedCmdline {
                line: "quiet nvidia_drm.modeset=0".into(),
                refused: vec![
                    "nvidia_drm.modeset is nvidia_drm.modeset=0 already, not nvidia_drm.modeset=1"
                        .into()
                ],
            }
        );
        assert_eq!(
            merge_cmdline("quiet", &args(&["a=1", "a=2"])).refused,
            ["a is a=1 already, not a=2"]
        );
        assert_eq!(merge_cmdline("quiet", &args(&["a=1 b=2"])).refused.len(), 1);
        assert_eq!(merge_cmdline("quiet", &args(&[""])).refused.len(), 1);
        // The real command line takes the table's NVIDIA arguments.
        let d = pacstrap("desktop-nvidia-blackwell.txt");
        let m = merge_cmdline(&crate::steps::cmdline("r", None), &d.cmdline);
        assert!(m.refused.is_empty(), "{m:?}");
        assert!(
            m.line.ends_with("nvidia_drm.fbdev=1 nvidia_drm.modeset=1"),
            "{m:?}"
        );
    }

    /// Audit IC-13: one conflicting argument left out the plan's every
    /// argument (the install fell back to its own line, so an unrelated
    /// row's conflict cost `nvidia_drm.modeset=1`). Now only the
    /// conflicting one is left out and named.
    #[test]
    fn one_conflicting_kernel_argument_leaves_out_only_itself() {
        let args = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let m = merge_cmdline(
            "root=UUID=r rw loglevel=3",
            &args(&["nvidia_drm.modeset=1", "loglevel=7", "nvidia_drm.fbdev=1"]),
        );
        assert_eq!(
            m.line,
            "root=UUID=r rw loglevel=3 nvidia_drm.modeset=1 nvidia_drm.fbdev=1"
        );
        assert_eq!(
            m.refused,
            ["loglevel is loglevel=3 already, not loglevel=7"]
        );
    }

    /// Audit IC-13: keys read at every occurrence take each value; two
    /// rows blacklisting two modules are not a conflict, in the table or
    /// on the line.
    #[test]
    fn a_key_read_at_every_occurrence_takes_each_value() {
        let args = |v: &[&str]| v.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>();
        let m = merge_cmdline(
            "quiet modprobe.blacklist=pcspkr",
            &args(&[
                "modprobe.blacklist=nouveau",
                "modprobe.blacklist=pcspkr",
                "console=tty0",
                "console=ttyS0,115200",
            ]),
        );
        assert_eq!(
            m.line,
            "quiet modprobe.blacklist=pcspkr modprobe.blacklist=nouveau console=tty0 console=ttyS0,115200"
        );
        assert!(m.refused.is_empty(), "{m:?}");
        let t = Table::parse(
            r#"
version = 1
[[row]]
id = "a"
reason = "r"
source = ["s"]
cmdline = ["modprobe.blacklist=nouveau"]
[[row.when]]
[row.when.usb]
vendor = 0x046d
[[row]]
id = "b"
reason = "r"
source = ["s"]
cmdline = ["modprobe.blacklist=pcspkr"]
[[row.when]]
[row.when.usb]
vendor = 0x046e
"#,
        );
        assert!(t.is_ok(), "{t:?}");
    }

    #[test]
    fn the_modprobe_file_names_its_rows_and_says_it_is_generated() {
        let t = Table::parse(
            r#"
version = 1
[[row]]
id = "a"
reason = """Sound on this codec
  needs it."""
source = ["s"]
modprobe = ["options snd_hda_intel power_save=0", "blacklist pcspkr"]
[[row.when]]
[row.when.usb]
vendor = 0x046d
[[row]]
id = "b"
reason = "r"
source = ["s"]
modprobe = ["blacklist pcspkr"]
services = ["x.service"]
[[row.when]]
[row.when.usb]
vendor = 0x046d
"#,
        );
        assert!(t.is_ok(), "{t:?}");
        let Ok(t) = t else { return };
        let m = crate::hardware_plan::Facts {
            usb: vec![(0x046d, 0xc52b)],
            ..crate::hardware_plan::Facts::default()
        };
        let plan = crate::hardware_plan::plan_for(&t, &m);
        let d = Decision::decide(
            &t,
            plan,
            "x86_64",
            Source::Pacstrap,
            &[],
            &mut Checks {
                arch: &mut |_| Ok(()),
                nonfree: &mut |_, _| Ok(()),
            },
        );
        assert_eq!(
            d.modprobe_conf().as_deref(),
            Some(
                "# Generated by Simurvan from the hardware plan (ADR 0042).\n\
                 # Not for editing: it is written again from the table. Why each line is\n\
                 # here: /var/lib/simurvan/hardware-plan.json, and\n\
                 # /usr/share/simurvan/config/hardware.toml for the rows.\n\
                 \n# a: Sound on this codec needs it.\n\
                 options snd_hda_intel power_save=0\nblacklist pcspkr\n"
            )
        );
        assert_eq!(strs(&d.services), ["x.service"]);
    }

    #[test]
    fn the_iso_e2e_refuses_every_package_the_table_can_give() {
        // The ISO E2E's VM must get nothing from the table; its jq pattern
        // must name every package a row gives, so a new row's package is
        // checked there too (ADR 0044).
        let p =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/e2e/iso-guest.sh");
        let guest = std::fs::read_to_string(p).unwrap_or_default();
        let pattern = guest
            .split_once(".plan.packages[] | select(test(\"")
            .and_then(|(_, rest)| rest.split_once("\"))"))
            .map(|(p, _)| p)
            .unwrap_or_default();
        let words: Vec<&str> = pattern.split('|').collect();
        assert!(
            words.len() > 5 && words.iter().all(|w| !w.is_empty()),
            "no pattern in iso-guest.sh: {pattern:?}"
        );
        let t = table();
        for r in &t.rows {
            for p in r.packages.iter().chain(&r.simurvan).chain(&r.nonfree) {
                assert!(
                    words.iter().any(|w| p.contains(w)),
                    "row {}: {p} is not in iso-guest.sh's pattern {pattern:?}",
                    r.id
                );
            }
        }
    }

    #[test]
    fn the_iso_e2e_checks_the_record_format_this_code_writes() {
        // The ISO E2E (tests/e2e/iso-guest.sh) reads the installed record;
        // a format bump that forgets it only fails 15 minutes into a VM run.
        let p =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../tests/e2e/iso-guest.sh");
        let guest = std::fs::read_to_string(p).unwrap_or_default();
        assert!(
            guest.contains(&format!(".format == {FORMAT} and")),
            "tests/e2e/iso-guest.sh must check .format == {FORMAT}"
        );
        // And the fields it reads are the ones this code writes (ADR 0043:
        // nothing of [simurvan-nonfree] on the VM, which has no NVIDIA GPU).
        let d = Decision::unavailable("x86_64", Source::Image, "x");
        let v: serde_json::Value = serde_json::from_str(&d.to_json()).unwrap_or_default();
        for (field, check) in [
            ("nonfree", "(.nonfree | length) == 0"),
            ("nonfree_repo", ".nonfree_repo == null"),
            ("added", "(.added | length) == 0"),
            ("kernel_cmdline", "(.kernel_cmdline | type)"),
            ("cached", "(.cached | length) == 0"),
            ("later", "(.later | length) == 0"),
        ] {
            assert!(v.get(field).is_some(), "the record has no {field}");
            assert!(
                guest.contains(check),
                "tests/e2e/iso-guest.sh must check {check}"
            );
        }
        assert!(
            guest.contains("'^\\[ ok \\] hardware +the hardware plan is on this machine'"),
            "tests/e2e/iso-guest.sh must check doctor's hardware check"
        );
        assert!(
            guest.contains("! systemctl is-enabled --quiet simurvan-hardware-later.timer"),
            "tests/e2e/iso-guest.sh must check that nothing waits for the first boot"
        );
        assert!(v["plan"].get("nonfree").is_some());
        assert!(guest.contains("(.plan.nonfree | length) == 0"));
        assert!(
            guest.contains(&format!("\\[{NONFREE_REPO}\\]")),
            "tests/e2e/iso-guest.sh must check that pacman.conf has no [{NONFREE_REPO}]"
        );
    }

    #[test]
    fn the_record_is_json_that_says_everything_and_is_the_same_every_time() {
        let mut d = pacstrap("laptop-intel-nvidia-turing.txt");
        d.kernel_cmdline = Some("root=UUID=r rw nvidia_drm.fbdev=1 nvidia_drm.modeset=1".into());
        d.enabled = vec!["thermald.service".into()];
        let j = d.to_json();
        assert!(j.ends_with("}\n"));
        assert_eq!(j, pacstrap_with(&d).to_json(), "byte for byte");
        let v: serde_json::Value = serde_json::from_str(&j).unwrap_or_default();
        assert_eq!(v["format"], 4);
        assert_eq!(v["source"], "pacstrap");
        assert_eq!(v["rows"][3]["later"], false);
        assert_eq!(v["later"].as_array().map(Vec::len), Some(0));
        assert_eq!(v["cached"].as_array().map(Vec::len), Some(0));
        assert_eq!(v["arch"], "x86_64");
        assert_eq!(v["table_sha256"].as_str().map(str::len), Some(64));
        assert_eq!(v["plan"]["primary_gpu"], "0000:00:02.0");
        assert_eq!(v["rows"][3]["row"], "nvidia-turing-and-newer");
        assert_eq!(v["rows"][3]["status"], "applied");
        assert_eq!(v["rows"][3]["because"][0], "pci 0000:01:00.0 [10de:1f91]");
        assert!(v["rows"][3].get("why").is_none());
        assert_eq!(v["added"][1], "libva-nvidia-driver");
        assert_eq!(v["added"][2], "nvidia-open");
        assert_eq!(v["enabled"][0], "thermald.service");
        assert_eq!(
            v["kernel_cmdline"],
            "root=UUID=r rw nvidia_drm.fbdev=1 nvidia_drm.modeset=1"
        );
        assert!(v["modprobe_file"].is_null());
        assert_eq!(v["fallback"].as_array().map(Vec::len), Some(0));
        assert_eq!(v["nonfree"].as_array().map(Vec::len), Some(0));
        assert!(v["nonfree_repo"].is_null());
        let p = pascal_with(Some("x")).to_json();
        let v: serde_json::Value = serde_json::from_str(&p).unwrap_or_default();
        assert_eq!(v["rows"][1]["status"], "pending");
        assert_eq!(v["plan"]["nonfree"][0], "nvidia-580xx");
        assert_eq!(v["rows"][1]["nonfree"][1], "nvidia-580xx-utils");
        assert_eq!(v["plan"]["simurvan"].as_array().map(Vec::len), Some(0));
    }

    /// The same decision made again from scratch, with what was written.
    fn pacstrap_with(d: &Decision) -> Decision {
        let mut again = pacstrap("laptop-intel-nvidia-turing.txt");
        again.kernel_cmdline.clone_from(&d.kernel_cmdline);
        again.enabled.clone_from(&d.enabled);
        again
    }

    /// A machine's programs for the update's state facts: `systemctl
    /// enable` links each unit as its `[Install]` section says; `mkinitcpio`
    /// builds nothing. Every call is kept.
    struct Later {
        root: std::path::PathBuf,
        seen: std::cell::RefCell<Vec<String>>,
    }

    impl simurvan_system::Exec for Later {
        fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
            self.seen
                .borrow_mut()
                .push(format!("{program} {}", args.join(" ")));
            match (program, args) {
                ("systemctl", ["enable", "--quiet", units @ ..]) => {
                    for u in units {
                        for l in simurvan_system::hardware_rows::install_links(&self.root, u) {
                            let l = self.root.join(l);
                            let _ = std::fs::create_dir_all(l.parent().unwrap_or(&self.root));
                            let _ = std::os::unix::fs::symlink(
                                format!("/usr/lib/systemd/system/{u}"),
                                l,
                            );
                        }
                    }
                    Ok(String::new())
                }
                ("mkinitcpio", ["-P"]) => Ok(String::new()),
                _ => Err(simurvan_system::Error::Invalid(format!(
                    "unexpected: {program} {args:?}"
                ))),
            }
        }

        fn live(&self, program: &str, _: &[&str]) -> Result<i32, simurvan_system::Error> {
            Err(simurvan_system::Error::Invalid(format!(
                "unexpected: {program}"
            )))
        }
    }

    /// What a row leaves on a machine: the services enabled, the module
    /// file's text, the kernel arguments.
    type Applied = (Vec<String>, Option<String>, Vec<String>);

    /// A machine root with every service's unit but `lack`.
    fn units_root(t: &Table, lack: &str) -> Option<tempfile::TempDir> {
        let d = tempfile::tempdir().ok()?;
        let dir = d.path().join("usr/lib/systemd/system");
        std::fs::create_dir_all(&dir).ok()?;
        for u in t.rows.iter().flat_map(|r| &r.services) {
            if u != lack {
                std::fs::write(
                    dir.join(u),
                    "[Service]\nExecStart=/x\n[Install]\nWantedBy=multi-user.target\n",
                )
                .ok()?;
            }
        }
        Some(d)
    }

    /// The install-time path for `d`: what `steps` enables (the applied
    /// rows' services the new system has), writes ([`Decision::modprobe_conf`])
    /// and puts on the kernel's command line.
    fn at_install(root: &Path, d: &Decision) -> Applied {
        let (have, _) = simurvan_system::hardware_rows::units_present(root, &d.services);
        (have, d.modprobe_conf(), d.cmdline.clone())
    }

    /// The later path: `record` on a machine whose pacman database holds
    /// `installed`, then the update's state facts converged, as
    /// `simurvan-hardware-later`'s `simurvan update --add` runs them.
    fn after_later(t: &Table, record: &str, installed: &[String]) -> Applied {
        let dir = units_root(t, "missing.service").expect("test fixture");
        let root = dir.path();
        let rec = root.join(RECORD.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(rec.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(&rec, record).is_ok());
        for p in installed {
            let d = root.join(format!("var/lib/pacman/local/{p}-1-1"));
            assert!(std::fs::create_dir_all(&d).is_ok());
            assert!(
                std::fs::write(d.join("desc"), format!("%NAME%\n{p}\n\n%VERSION%\n1-1\n")).is_ok()
            );
        }
        let m = simurvan_system::Machine {
            root: root.to_owned(),
            exec: Later {
                root: root.to_owned(),
                seen: std::cell::RefCell::new(Vec::new()),
            },
            arch: simurvan_system::Arch::X86_64,
        };
        let done = simurvan_system::state::converge(&m);
        assert!(
            done.as_ref().is_ok_and(|d| d.skipped.is_empty()),
            "{done:?}"
        );
        // Once: a second update runs nothing.
        let calls = m.exec.seen.borrow().len();
        assert_eq!(
            simurvan_system::state::converge(&m).ok(),
            Some(simurvan_system::state::Converged::default())
        );
        assert_eq!(m.exec.seen.borrow().len(), calls, "{:?}", m.exec.seen);
        let modprobe = std::fs::read_to_string(m.path(MODPROBE)).ok();
        // The initramfs is built again exactly when module lines came.
        assert_eq!(
            m.exec.seen.borrow().iter().any(|c| c == "mkinitcpio -P"),
            modprobe.is_some(),
            "{:?}",
            m.exec.seen
        );
        let enabled = t
            .rows
            .iter()
            .flat_map(|r| r.services.iter().cloned())
            .collect::<BTreeSet<_>>()
            .into_iter()
            .filter(|u| {
                simurvan_system::hardware_rows::unit_exists(root, u)
                    && root
                        .join("etc/systemd/system/multi-user.target.wants")
                        .join(u)
                        .is_symlink()
            })
            .collect();
        (
            enabled,
            modprobe,
            simurvan_system::state::hardware_params(&m),
        )
    }

    /// The table, with rows that give what no row of it gives yet: module
    /// lines, a unit the system lacks, and no package at all.
    fn with_test_rows() -> Table {
        let mut t = table();
        let base_row = t.rows.iter().find(|r| r.id == "intel-thermald").cloned();
        assert!(base_row.is_some(), "the thermald row");
        let Some(base_row) = base_row else { return t };
        let mut extra = Vec::new();
        let mut r = base_row.clone();
        r.id = "test-modprobe".into();
        r.reason = "Module  lines\n and a service".into();
        r.modprobe = vec![
            "options snd_hda_intel power_save=0".into(),
            "blacklist pcspkr".into(),
        ];
        extra.push(r);
        let mut r = base_row.clone();
        r.id = "test-missing-unit".into();
        r.services = vec!["missing.service".into(), "thermald.service".into()];
        extra.push(r);
        let mut r = base_row;
        r.id = "test-no-packages".into();
        r.packages = Vec::new();
        r.cmdline = vec!["mem_sleep_default=deep".into()];
        r.modprobe = vec!["options i915 enable_psr=0".into()];
        extra.push(r);
        t.rows.extend(extra);
        t
    }

    #[test]
    fn a_row_installed_later_is_applied_exactly_as_the_install_applies_it() {
        // ADR 0046's risk: the later path gave a row its packages and kernel
        // arguments only. Every row of the table, and rows that give what no
        // row gives yet (module lines, a unit the system lacks), each alone
        // on a machine: applied by the install, or left for later by an
        // install from the image or found at boot, then installed by
        // simurvan-hardware-later's update. The machine ends the same.
        let t = with_test_rows();

        let mut compared = 0;
        let mut gave_service = false;
        let mut gave_modprobe = false;
        let mut gave_cmdline = false;
        for row in t.rows.clone() {
            let plan = Plan {
                fired: vec![crate::hardware_plan::Fired {
                    row: row.id.clone(),
                    reason: row.reason.clone(),
                    because: vec!["test".into()],
                }],
                ..Plan::default()
            };
            let dir = units_root(&t, "missing.service").expect("test fixture");
            // The install, everything available.
            let now = Decision::decide(
                &t,
                plan.clone(),
                "x86_64",
                Source::Pacstrap,
                &[],
                &mut Checks {
                    arch: &mut |_| Ok(()),
                    nonfree: &mut |_, _| Ok(()),
                },
            );
            let want = at_install(dir.path(), &now);
            let all: Vec<String> = row.packages.iter().chain(&row.nonfree).cloned().collect();
            if now.rows[0].applied() {
                gave_service |= !want.0.is_empty();
                gave_modprobe |= want.1.is_some();
                gave_cmdline |= !want.2.is_empty();
            } else {
                // A row of [simurvan]: neither path applies it.
                assert!(!row.simurvan.is_empty(), "{}", row.id);
            }
            // Left for later by an install from the image without a cache.
            let image = Decision::decide(
                &t,
                plan.clone(),
                "x86_64",
                Source::Image,
                &[],
                &mut Checks {
                    arch: &mut |m| Err(not_in_cache(m, "test")),
                    nonfree: &mut |_, nf| Err(nonfree_not_in_image(nf)),
                },
            );
            if image.rows[0].later {
                assert_eq!(
                    after_later(&t, &image.to_json(), &all),
                    want,
                    "{}: left for later by the install",
                    row.id
                );
                // Not installed yet: nothing of the row.
                if !all.is_empty() {
                    assert_eq!(
                        after_later(&t, &image.to_json(), &[]),
                        (Vec::new(), None, Vec::new()),
                        "{}: waiting",
                        row.id
                    );
                }
                compared += 1;
            }
            // Found at boot (ADR 0046) on a machine installed without it.
            let mut record = serde_json::json!({"format": FORMAT, "rows": [], "later": []});
            let found = crate::hardware_boot::compare(&t, &plan, &record, &BTreeSet::new());
            assert!(found.is_ok(), "{found:?}");
            let found = found.unwrap_or_default();
            assert!(crate::hardware_boot::merge(&mut record, &found, 1).is_ok());
            if found.added.first().is_some_and(|o| o.later) {
                assert_eq!(
                    after_later(&t, &record.to_string(), &all),
                    want,
                    "{}: found at boot",
                    row.id
                );
                compared += 1;
            } else {
                assert!(
                    !row.simurvan.is_empty() || !now.rows[0].gives(),
                    "{}: found at boot but not left for later",
                    row.id
                );
            }
        }
        assert!(compared > t.rows.len(), "{compared}");
        assert!(gave_service && gave_modprobe && gave_cmdline);
    }

    #[test]
    fn installed_names_come_from_the_local_database() {
        let t = tempfile::tempdir().expect("temp dir");
        for (dir, name) in [
            ("nvidia-utils-580.1-1", "nvidia-utils"),
            ("intel-ucode-20261111-1", "intel-ucode"),
        ] {
            let p = t.path().join("var/lib/pacman/local").join(dir);
            assert!(std::fs::create_dir_all(&p).is_ok());
            assert!(
                std::fs::write(
                    p.join("desc"),
                    format!("%FILENAME%\nx\n\n%NAME%\n{name}\n\n%VERSION%\n1\n")
                )
                .is_ok()
            );
        }
        let none = t.path().join("var/lib/pacman/local/broken-1-1");
        assert!(std::fs::create_dir_all(none).is_ok());
        assert_eq!(
            installed_names(t.path()).into_iter().collect::<Vec<_>>(),
            ["intel-ucode", "nvidia-utils"]
        );
        assert!(installed_names(&t.path().join("nowhere")).is_empty());
    }
}
