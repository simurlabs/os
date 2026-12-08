//! Kernel modules built on the machine by DKMS (ADR 0068 decision 3).
//!
//! A row of the hardware table can give a module that is built on the
//! machine instead of shipped built: Broadcom's `wl`, from Arch's
//! `broadcom-wl-dkms`. DKMS builds it inside the pacman transaction that
//! brings the package or a kernel (its alpm hook, `70-dkms-install`), for
//! every kernel whose headers are installed, and says nothing that stops
//! the transaction when a build fails: the kernel is installed all the
//! same, without the module. So the transaction's word is not taken. This
//! module reads the outcome from the files, for every installed kernel:
//!
//! * the installed kernels are the module trees with a `pkgbase` file
//!   (`/usr/lib/modules/<release>/pkgbase`, which every Arch kernel package
//!   writes and the update's health check already reads);
//! * a kernel has the module when a file `<module>.ko` (or `.ko.zst`,
//!   `.ko.xz`, `.ko.gz`) is anywhere in its tree, as DKMS installs it
//!   (`updates/dkms/` today);
//! * a kernel without it either has no headers (`<release>/build/include`,
//!   what DKMS's own hook checks before it builds), so DKMS never tried, or
//!   has them and the build failed; DKMS's log of its last build of the
//!   module is named when it is there.
//!
//! Each [`Gap`] is one module missing for one kernel, with its cause, the
//! words a person reads, and the one thing that clears it. Its [`Gap::key`]
//! names the kernel package, not the release: the update's health check
//! compares the problems before and after by key, so a kernel that had the
//! module and loses it in an update is a new problem (the update is undone:
//! the kernel is held back), while one that never had it stays the same
//! problem across releases and never blocks an update that may fix it.
//!
//! Secure Boot's machine-local key (ADR 0053, ADR 0068 decision 6) does
//! not exist yet. When it does, a module must also be signed with it: a
//! [`Signer`] says so for one module file, and [`gaps`] reports one that is
//! not as [`Cause::Unsigned`]. Until that step builds the key, every caller
//! passes no signer and nothing here says a module is signed.
//!
//! Everything here reads files; nothing is changed.

use std::path::{Path, PathBuf};

/// Where the installed kernels' module trees are.
pub const MODULES: &str = "/usr/lib/modules";
/// DKMS's own tree: sources, builds and their logs.
pub const DKMS_TREE: &str = "/var/lib/dkms";
/// Where DKMS packages put their source and `dkms.conf`.
pub const SOURCE_TREE: &str = "/usr/src";

/// An installed kernel.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct Kernel {
    /// Its package (`linux`, `linux-lts`), from the tree's `pkgbase`.
    pub pkgbase: String,
    /// Its release, the module tree's name (`7.3.6-arch1-1`).
    pub release: String,
}

impl Kernel {
    /// Its headers' package, as Arch names them (`linux-headers`).
    pub fn headers(&self) -> String {
        format!("{}-headers", self.pkgbase)
    }
}

/// Every installed kernel under `root`, sorted.
pub fn kernels(root: &Path) -> Vec<Kernel> {
    let dir = root.join(MODULES.trim_start_matches('/'));
    let mut out: Vec<Kernel> = std::fs::read_dir(dir)
        .into_iter()
        .flatten()
        .filter_map(Result::ok)
        .filter_map(|e| {
            let pkgbase = std::fs::read_to_string(e.path().join("pkgbase")).ok()?;
            let pkgbase = pkgbase.trim();
            (!pkgbase.is_empty()).then(|| Kernel {
                pkgbase: pkgbase.to_owned(),
                release: e.file_name().to_string_lossy().into_owned(),
            })
        })
        .collect();
    out.sort();
    out
}

/// Why a kernel lacks a module.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Cause {
    /// The kernel's headers are not installed: DKMS cannot build for it.
    NoHeaders,
    /// DKMS had the headers and did not build the module; `log` is its log
    /// of the module's last build, when there is one.
    NotBuilt { log: Option<String> },
    /// Built, but not signed with the machine-local Secure Boot key (once
    /// that key exists: [`Signer`]); `why` is the signer's word.
    Unsigned { why: String },
}

/// One module missing (or not usable) for one installed kernel.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Gap {
    pub module: String,
    pub kernel: Kernel,
    pub cause: Cause,
}

impl Gap {
    /// The key the update's health check compares by: the module and the
    /// kernel package, not its release (see the module's documentation).
    pub fn key(&self) -> String {
        format!("dkms:{}:{}", self.module, self.kernel.pkgbase)
    }

    /// What is wrong, in a line.
    pub fn text(&self) -> String {
        let k = &self.kernel;
        match &self.cause {
            Cause::NoHeaders => format!(
                "the {} module is not built for {} {}: its headers ({}) are not installed",
                self.module,
                k.pkgbase,
                k.release,
                k.headers()
            ),
            Cause::NotBuilt { log } => format!(
                "the {} module did not build for {} {} (DKMS){}",
                self.module,
                k.pkgbase,
                k.release,
                log.as_ref()
                    .map(|l| format!("; its build log is {l}"))
                    .unwrap_or_default()
            ),
            Cause::Unsigned { why } => format!(
                "the {} module for {} {} is not signed with this machine's Secure Boot key: {why}",
                self.module, k.pkgbase, k.release
            ),
        }
    }

    /// The one thing that clears it.
    pub fn action(&self) -> String {
        match &self.cause {
            Cause::NoHeaders => format!(
                "sudo simurvan update --add {}: DKMS builds {} for it in that update",
                self.kernel.headers(),
                self.module
            ),
            Cause::NotBuilt { .. } => format!(
                "nothing to type: every Simurvan update builds {} again, and one that brings a version of it that builds for this kernel fixes it",
                self.module
            ),
            Cause::Unsigned { .. } => "sudo simurvan update signs it again".to_owned(),
        }
    }

    /// The one thing that clears it when it holds a kernel update back
    /// (ADR 0069): the kernel waits, so that is what moves.
    pub fn held_action(&self) -> String {
        match &self.cause {
            Cause::NotBuilt { .. } => format!(
                "nothing to type: every Simurvan update tries {} again, and the first one whose {} builds for it installs it",
                self.kernel.pkgbase, self.module
            ),
            Cause::NoHeaders | Cause::Unsigned { .. } => self.action(),
        }
    }
}

/// The check of one built module file against the machine-local Secure
/// Boot key (ADR 0053), once that key exists: `Err` with why when the file
/// is not signed with it.
pub trait Signer {
    /// # Errors
    ///
    /// When `module` is not signed with the key, saying why.
    fn signed(&self, module: &Path) -> Result<(), String>;
}

/// The file of `module` in `kernel`'s tree under `root`, if built: a file
/// `<module>.ko` or compressed, anywhere in the tree, `-` and `_` the same
/// as the kernel counts them.
pub fn module_file(root: &Path, kernel: &Kernel, module: &str) -> Option<PathBuf> {
    let want = module.replace('-', "_");
    let tree = root
        .join(MODULES.trim_start_matches('/'))
        .join(&kernel.release);
    let mut todo = vec![tree];
    let mut found = Vec::new();
    while let Some(dir) = todo.pop() {
        for e in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let Ok(t) = e.file_type() else { continue };
            let name = e.file_name().to_string_lossy().into_owned();
            // `build` and `source` are the headers (a tree, or a link to
            // one), never modules.
            if t.is_dir()
                && !(dir.ends_with(&kernel.release) && matches!(name.as_str(), "build" | "source"))
            {
                todo.push(e.path());
            } else if t.is_file()
                && [".ko", ".ko.zst", ".ko.xz", ".ko.gz"].iter().any(|x| {
                    name.strip_suffix(x)
                        .is_some_and(|n| n.replace('-', "_") == want)
                })
            {
                found.push(e.path());
            }
        }
    }
    found.sort();
    found.into_iter().next()
}

/// Whether `kernel` has its headers installed, as DKMS's hook checks.
pub fn has_headers(root: &Path, kernel: &Kernel) -> bool {
    root.join(MODULES.trim_start_matches('/'))
        .join(&kernel.release)
        .join("build/include")
        .is_dir()
}

/// DKMS's log of the last build of the package that builds `module`
/// (`/var/lib/dkms/<name>/<version>/build/make.log`), found through the
/// `dkms.conf` that names it (`BUILT_MODULE_NAME[n]="module"`), when
/// exactly one package builds it and the log is there.
pub fn build_log(root: &Path, module: &str) -> Option<String> {
    let src = root.join(SOURCE_TREE.trim_start_matches('/'));
    let mut logs = Vec::new();
    for e in std::fs::read_dir(src).into_iter().flatten().flatten() {
        let Ok(conf) = std::fs::read_to_string(e.path().join("dkms.conf")) else {
            continue;
        };
        if !builds(&conf, module) {
            continue;
        }
        let (Some(name), Some(version)) = (
            value(&conf, "PACKAGE_NAME"),
            value(&conf, "PACKAGE_VERSION"),
        ) else {
            continue;
        };
        let log = format!("{DKMS_TREE}/{name}/{version}/build/make.log");
        if root.join(log.trim_start_matches('/')).is_file() {
            logs.push(log);
        }
    }
    (logs.len() == 1).then(|| logs.remove(0))
}

/// `KEY="value"` (or unquoted) of a `dkms.conf`, when it is a plain value.
fn value(conf: &str, key: &str) -> Option<String> {
    conf.lines().find_map(|l| {
        let v = l.trim().strip_prefix(key)?.strip_prefix('=')?;
        let v = v.trim().trim_matches('"');
        (!v.is_empty() && !v.contains(['$', '`', ' '])).then(|| v.to_owned())
    })
}

/// Whether a `dkms.conf` builds `module` (`BUILT_MODULE_NAME[n]=...`).
fn builds(conf: &str, module: &str) -> bool {
    conf.lines().any(|l| {
        let l = l.trim();
        l.strip_prefix("BUILT_MODULE_NAME[")
            .and_then(|r| r.split_once("]="))
            .is_some_and(|(n, v)| {
                n.chars().all(|c| c.is_ascii_digit())
                    && v.trim().trim_matches('"').replace('-', "_") == module.replace('-', "_")
            })
    })
}

/// Every `module` missing, or not usable, for an installed kernel under
/// `root`, in the order of `modules`, then kernels. `signer` is the
/// machine-local key's check once it exists (see the module's
/// documentation); `None` checks no signature.
pub fn gaps(root: &Path, modules: &[String], signer: Option<&dyn Signer>) -> Vec<Gap> {
    let ks = kernels(root);
    let mut out = Vec::new();
    for module in modules {
        for k in &ks {
            let cause = match module_file(root, k, module) {
                Some(file) => match signer.map(|s| s.signed(&file)) {
                    Some(Err(why)) => Some(Cause::Unsigned { why }),
                    Some(Ok(())) | None => None,
                },
                None if !has_headers(root, k) => Some(Cause::NoHeaders),
                None => Some(Cause::NotBuilt {
                    log: build_log(root, module),
                }),
            };
            if let Some(cause) = cause {
                out.push(Gap {
                    module: module.clone(),
                    kernel: k.clone(),
                    cause,
                });
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    fn put(root: &Path, rel: &str, text: &str) {
        let p = root.join(rel);
        assert!(std::fs::create_dir_all(p.parent().unwrap_or(root)).is_ok());
        assert!(std::fs::write(p, text).is_ok());
    }

    /// A kernel package's tree: `pkgbase`, a module of its own, and its
    /// headers when `headers`.
    fn kernel(root: &Path, release: &str, pkgbase: &str, headers: bool) {
        put(
            root,
            &format!("usr/lib/modules/{release}/pkgbase"),
            &format!("{pkgbase}\n"),
        );
        put(
            root,
            &format!("usr/lib/modules/{release}/kernel/drivers/net/wireless/x.ko.zst"),
            "x",
        );
        if headers {
            put(
                root,
                &format!("usr/lib/modules/{release}/build/include/linux/x.h"),
                "",
            );
            put(
                root,
                &format!("usr/lib/modules/{release}/build/Makefile"),
                "",
            );
        }
    }

    const CONF: &str = "PACKAGE_NAME=\"broadcom-wl\"\nPACKAGE_VERSION=\"6.30.223.271\"\nAUTOINSTALL=\"yes\"\n\nBUILT_MODULE_NAME[0]=\"wl\"\nDEST_MODULE_LOCATION[0]=\"/kernel/drivers/net/wireless\"\n";

    fn wl() -> Vec<String> {
        vec!["wl".to_owned()]
    }

    #[test]
    fn every_installed_kernel_is_read_from_its_pkgbase() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel(r, "7.3.6-arch1-1", "linux", true);
        kernel(r, "6.18.65-1-lts", "linux-lts", false);
        // A tree a removed kernel left behind (DKMS's own files): no pkgbase.
        put(
            r,
            "usr/lib/modules/7.2.1-arch1-1/updates/dkms/wl.ko.zst",
            "",
        );
        assert_eq!(
            kernels(r),
            [
                Kernel {
                    pkgbase: "linux".into(),
                    release: "7.3.6-arch1-1".into()
                },
                Kernel {
                    pkgbase: "linux-lts".into(),
                    release: "6.18.65-1-lts".into()
                },
            ]
        );
        assert_eq!(kernels(&r.join("nothing")), Vec::new());
    }

    #[test]
    fn a_built_module_is_found_wherever_dkms_put_it() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel(r, "7.3.6-arch1-1", "linux", true);
        let k = &kernels(r)[0];
        assert!(module_file(r, k, "wl").is_none());
        // A header named like the module is not the module.
        put(r, "usr/lib/modules/7.3.6-arch1-1/build/wl.ko", "");
        assert!(module_file(r, k, "wl").is_none());
        put(
            r,
            "usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst",
            "",
        );
        assert_eq!(
            module_file(r, k, "wl"),
            Some(r.join("usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst"))
        );
        assert_eq!(gaps(r, &wl(), None), Vec::new());
        // `-` and `_` are one to the kernel.
        put(
            r,
            "usr/lib/modules/7.3.6-arch1-1/updates/dkms/foo-bar.ko.xz",
            "",
        );
        assert!(module_file(r, k, "foo_bar").is_some());
        // Not a module: wl.ko.sig, owl.ko.
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel(r, "7.3.6-arch1-1", "linux", true);
        put(r, "usr/lib/modules/7.3.6-arch1-1/updates/wl.ko.sig", "");
        put(r, "usr/lib/modules/7.3.6-arch1-1/updates/owl.ko", "");
        assert!(module_file(r, &kernels(r)[0], "wl").is_none());
    }

    #[test]
    fn each_kernel_without_the_module_is_one_gap_with_its_cause_and_action() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel(r, "7.4.1-arch1-1", "linux", true);
        kernel(r, "6.18.65-1-lts", "linux-lts", false);
        put(r, "usr/src/broadcom-wl-6.30.223.271/dkms.conf", CONF);
        let g = gaps(r, &wl(), None);
        assert_eq!(g.len(), 2, "{g:?}");
        assert_eq!(g[0].key(), "dkms:wl:linux");
        assert_eq!(g[0].cause, Cause::NotBuilt { log: None });
        assert_eq!(
            g[0].text(),
            "the wl module did not build for linux 7.4.1-arch1-1 (DKMS)"
        );
        assert!(
            g[0].action().starts_with("nothing to type"),
            "{}",
            g[0].action()
        );
        assert_eq!(g[1].key(), "dkms:wl:linux-lts");
        assert_eq!(g[1].cause, Cause::NoHeaders);
        assert_eq!(
            g[1].text(),
            "the wl module is not built for linux-lts 6.18.65-1-lts: its headers (linux-lts-headers) are not installed"
        );
        assert_eq!(
            g[1].action(),
            "sudo simurvan update --add linux-lts-headers: DKMS builds wl for it in that update"
        );
        // DKMS's log of the failed build is named once it is there.
        put(
            r,
            "var/lib/dkms/broadcom-wl/6.30.223.271/build/make.log",
            "error\n",
        );
        assert_eq!(
            gaps(r, &wl(), None)[0].text(),
            "the wl module did not build for linux 7.4.1-arch1-1 (DKMS); its build log is /var/lib/dkms/broadcom-wl/6.30.223.271/build/make.log"
        );
        // Nothing to check, nothing missing.
        assert_eq!(gaps(r, &[], None), Vec::new());
    }

    #[test]
    fn the_key_names_the_kernel_package_so_a_release_change_is_the_same_problem() {
        let a = Gap {
            module: "wl".into(),
            kernel: Kernel {
                pkgbase: "linux".into(),
                release: "7.3.6-arch1-1".into(),
            },
            cause: Cause::NotBuilt { log: None },
        };
        let mut b = a.clone();
        b.kernel.release = "7.4.1-arch1-1".into();
        assert_eq!(a.key(), b.key());
        b.kernel.pkgbase = "linux-t2".into();
        assert_ne!(a.key(), b.key());
    }

    #[test]
    fn a_dkms_conf_is_read_only_for_plain_values() {
        assert!(builds(CONF, "wl"));
        assert!(!builds(CONF, "w"));
        assert!(builds("BUILT_MODULE_NAME[1]=nvidia-drm\n", "nvidia_drm"));
        assert!(!builds("BUILT_MODULE_NAME[x]=wl\n", "wl"));
        assert_eq!(value(CONF, "PACKAGE_NAME").as_deref(), Some("broadcom-wl"));
        assert_eq!(value("PACKAGE_VERSION=$(cat v)\n", "PACKAGE_VERSION"), None);
        // Two packages building one module: whose log is it? Not said.
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        put(
            r,
            "usr/src/a-1/dkms.conf",
            "PACKAGE_NAME=a\nPACKAGE_VERSION=1\nBUILT_MODULE_NAME[0]=wl\n",
        );
        put(
            r,
            "usr/src/b-1/dkms.conf",
            "PACKAGE_NAME=b\nPACKAGE_VERSION=1\nBUILT_MODULE_NAME[0]=wl\n",
        );
        put(r, "var/lib/dkms/a/1/build/make.log", "");
        assert_eq!(
            build_log(r, "wl").as_deref(),
            Some("/var/lib/dkms/a/1/build/make.log")
        );
        put(r, "var/lib/dkms/b/1/build/make.log", "");
        assert_eq!(build_log(r, "wl"), None);
    }

    /// The machine-local key's check, as the step that builds the key
    /// will give it (ADR 0053): here, a file whose text says "signed".
    struct Key;
    impl Signer for Key {
        fn signed(&self, module: &Path) -> Result<(), String> {
            match std::fs::read_to_string(module) {
                Ok(t) if t == "signed" => Ok(()),
                _ => Err("no signature by the machine's key".into()),
            }
        }
    }

    #[test]
    fn once_a_signer_exists_an_unsigned_module_is_a_gap_and_without_one_nothing_is_claimed() {
        let t = tempfile::tempdir().expect("temp dir");
        let r = t.path();
        kernel(r, "7.3.6-arch1-1", "linux", true);
        put(
            r,
            "usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst",
            "built",
        );
        // No key (every machine today): a built module is all there is to
        // check.
        assert_eq!(gaps(r, &wl(), None), Vec::new());
        let g = gaps(r, &wl(), Some(&Key));
        assert_eq!(g.len(), 1);
        assert_eq!(
            g[0].text(),
            "the wl module for linux 7.3.6-arch1-1 is not signed with this machine's Secure Boot key: no signature by the machine's key"
        );
        put(
            r,
            "usr/lib/modules/7.3.6-arch1-1/updates/dkms/wl.ko.zst",
            "signed",
        );
        assert_eq!(gaps(r, &wl(), Some(&Key)), Vec::new());
    }
}
