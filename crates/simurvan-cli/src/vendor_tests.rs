#![allow(clippy::expect_used, clippy::unwrap_used, clippy::panic)]
use super::*;
use std::cell::RefCell;

fn recipe(kind: Kind, sha: &str) -> Vendor {
    let mut files = BTreeMap::new();
    files.insert(
        "x86_64".to_owned(),
        VendorFile {
            url: "https://vendor.example/claude".to_owned(),
            sha256: sha.to_owned(),
            mb: 1,
        },
    );
    let mut bin = BTreeMap::new();
    if kind != Kind::Deb {
        bin.insert("claude".to_owned(), "claude".to_owned());
    }
    Vendor {
        version: "2.1.352".to_owned(),
        licence: "LicenseRef-Anthropic-Commercial-Terms".to_owned(),
        page: "https://vendor.example/".to_owned(),
        kind,
        depends: Vec::new(),
        files,
        bin,
        desktop: None,
    }
}

fn sha_hex(b: &[u8]) -> String {
    Sha256::digest(b).iter().fold(String::new(), |mut s, x| {
        let _ = write!(s, "{x:02x}");
        s
    })
}

/// Plays the programs the lane runs: curl writes `payload` where it is
/// told; `install` copies; bsdtar -cf keeps what it would pack; the rest
/// succeed. Every call is recorded.
struct Vend {
    log: RefCell<Vec<String>>,
    payload: Vec<u8>,
    packed: RefCell<Option<(String, String)>>,
    /// The modes of the packed tree's folders and the command's file.
    modes: RefCell<Vec<(String, u32)>>,
    /// The modes of the folders above the app's, as the unpacking met them.
    unpack_modes: RefCell<Vec<u32>>,
    /// What `pacman-conf LocalFileSigLevel` says; `None`: it fails.
    siglevel: Option<String>,
    /// curl leaves a link to this file instead of the download.
    curl_link: Option<PathBuf>,
    /// pacman -U's exit code.
    pacman_code: i32,
}
impl Vend {
    fn new(payload: &[u8]) -> Self {
        Self {
            log: RefCell::new(Vec::new()),
            payload: payload.to_vec(),
            packed: RefCell::new(None),
            modes: RefCell::new(Vec::new()),
            unpack_modes: RefCell::new(Vec::new()),
            siglevel: Some("PackageOptional\nPackageTrustedOnly\n".to_owned()),
            curl_link: None,
            pacman_code: 0,
        }
    }
}
impl Exec for Vend {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, simurvan_system::Error> {
        self.log
            .borrow_mut()
            .push(format!("{program} {}", args.join(" ")));
        let inner: Vec<&str> = if program == "setpriv" {
            args.iter()
                .skip_while(|a| **a != "--")
                .skip(1)
                .copied()
                .collect()
        } else {
            std::iter::once(program)
                .chain(args.iter().copied())
                .collect()
        };
        match inner.first().copied() {
            Some("pacman-conf") => {
                return self
                    .siglevel
                    .clone()
                    .ok_or_else(|| simurvan_system::Error::Invalid("pacman-conf: no".to_owned()));
            }
            Some("curl") => {
                let at = inner.iter().position(|a| *a == "--output").unwrap();
                if let Some(to) = &self.curl_link {
                    std::os::unix::fs::symlink(to, inner[at + 1]).unwrap();
                } else {
                    std::fs::write(inner[at + 1], &self.payload).unwrap();
                }
            }
            Some("install") => {
                let n = inner.len();
                // own, opt/simurvan-vendor, opt, tree.
                for up in Path::new(inner[n - 1]).ancestors().skip(1).take(4) {
                    let md = std::fs::metadata(up).unwrap();
                    self.unpack_modes
                        .borrow_mut()
                        .push(md.permissions().mode() & 0o7777);
                }
                std::fs::copy(inner[n - 2], inner[n - 1]).unwrap();
                let m = inner.iter().position(|a| *a == "-m").unwrap();
                let mode = u32::from_str_radix(inner[m + 1], 8).unwrap();
                std::fs::set_permissions(inner[n - 1], std::fs::Permissions::from_mode(mode))
                    .unwrap();
            }
            Some("bsdtar") if inner.get(1) == Some(&"-cf") => {
                let c = inner.iter().position(|a| *a == "-C").unwrap();
                let tree = Path::new(inner[c + 1]);
                let info = std::fs::read_to_string(tree.join(".PKGINFO")).unwrap();
                let link = std::fs::read_link(tree.join("usr/bin/claude"))
                    .map(|p| p.display().to_string())
                    .unwrap_or_default();
                *self.packed.borrow_mut() = Some((info, link));
                for rel in [
                    "opt",
                    "opt/simurvan-vendor",
                    "opt/simurvan-vendor/claude-code",
                    "opt/simurvan-vendor/claude-code/claude",
                    "usr",
                    "usr/bin",
                ] {
                    if let Ok(md) = std::fs::symlink_metadata(tree.join(rel)) {
                        self.modes
                            .borrow_mut()
                            .push((rel.to_owned(), md.permissions().mode() & 0o7777));
                    }
                }
            }
            _ => {}
        }
        Ok(String::new())
    }
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, simurvan_system::Error> {
        let code = if program == "pacman" {
            self.pacman_code
        } else {
            0
        };
        self.output(program, args).map(|_| code)
    }
}

fn machine(root: &Path, payload: &[u8]) -> Machine<Vend> {
    Machine {
        root: root.to_path_buf(),
        exec: Vend::new(payload),
        arch: Arch::X86_64,
    }
}

#[test]
fn a_recipe_pins_an_https_file_by_sha256_and_is_for_licences_that_forbid_passing_it_on() {
    let good = recipe(Kind::Binary, &"a".repeat(64));
    assert!(good.check("claude-code").is_ok());

    let mut r = good.clone();
    r.licence = "MIT".to_owned();
    assert!(r.check("x").unwrap_err().contains("[simurvan]"));
    let mut r = good.clone();
    r.files.get_mut("x86_64").unwrap().sha256 = "A".repeat(64);
    assert!(r.check("x").is_err());
    let mut r = good.clone();
    r.files.get_mut("x86_64").unwrap().sha256 = "a".repeat(63);
    assert!(r.check("x").is_err());
    let mut r = good.clone();
    r.files.get_mut("x86_64").unwrap().url = "http://vendor.example/claude".to_owned();
    assert!(r.check("x").is_err());
    let mut r = good.clone();
    r.files
        .insert("riscv64".to_owned(), good.files["x86_64"].clone());
    assert!(r.check("x").is_err());
    let mut r = good.clone();
    r.version = "2.1-1".to_owned();
    assert!(
        r.check("x").is_err(),
        "a dash is pacman's release separator"
    );
    let mut r = good.clone();
    r.bin
        .insert("claude".to_owned(), "../../usr/bin/sh".to_owned());
    assert!(r.check("x").is_err());
    let mut r = good.clone();
    r.bin.insert("claude".to_owned(), "/usr/bin/sh".to_owned());
    assert!(r.check("x").is_err());
    let mut r = good;
    r.bin.clear();
    assert!(r.check("x").is_err(), "a binary names its command");
    assert!(
        recipe(Kind::Deb, &"a".repeat(64))
            .check("claude-desktop")
            .is_ok()
    );
}

#[test]
fn a_file_that_is_not_the_pinned_one_is_refused_before_anything_is_unpacked() {
    let tmp = tempfile::tempdir().unwrap();
    let m = machine(tmp.path(), b"something else");
    let v = recipe(Kind::Binary, &sha_hex(b"the vendor's claude"));
    let err = install_on(&m, "claude-code", "Claude Code", &v).unwrap_err();
    assert!(
        err.contains("refused") && err.contains("nothing was installed"),
        "{err}"
    );
    assert!(
        err.contains(&sha_hex(b"something else")) && err.contains(&v.files["x86_64"].sha256),
        "{err}"
    );
    let log = m.exec.log.borrow();
    // Downloaded as nobody, never gaining a privilege; then nothing more.
    let curl = log
        .iter()
        .find(|l| l.contains(" curl "))
        .expect("a download");
    assert!(
        curl.starts_with("setpriv --reuid ")
            && curl.contains(" --clear-groups --no-new-privs -- curl -q --fail"),
        "{curl}"
    );
    // A user ID of its own, no account's and no other process's: never
    // `nobody`, whom other services run as (review on #425).
    let uid: u32 = curl.split(' ').nth(2).unwrap().parse().expect("a number");
    assert!(uid >= PRIVATE_IDS.0 && uid <= PRIVATE_IDS.1, "{uid}");
    assert!(curl.contains(&format!("--regid {uid} ")), "{curl}");
    assert!(
        log.iter()
            .any(|l| l.starts_with(&format!("chown -R {uid}:{uid} "))),
        "{log:?}"
    );
    assert!(
        curl.contains("--proto =https --proto-redir =https"),
        "{curl}"
    );
    // A stalled server ends the download (the update lock is held), with
    // no short total limit (LM Studio's file is over 1 GB).
    assert!(
        curl.contains("--connect-timeout 30 --speed-limit 1024 --speed-time 60 ")
            && !curl.contains("--max-time"),
        "{curl}"
    );
    // No bigger than the pinned size allows (1 MB + a quarter + 16 MiB).
    assert!(curl.contains("--max-filesize 17825792 "), "{curl}");
    assert!(
        !log.iter().any(|l| l.contains("install -m")
            || l.contains("bsdtar")
            || l.contains("unsquashfs")
            || l.starts_with("pacman -U")),
        "{log:?}"
    );
    assert!(
        !tmp.path().join(WORK).join("claude-code").exists(),
        "the work folder is left behind"
    );
}

#[test]
fn the_pinned_file_becomes_a_pacman_package_that_owns_every_file() {
    let tmp = tempfile::tempdir().unwrap();
    let payload = b"the vendor's claude";
    let m = machine(tmp.path(), payload);
    let mut v = recipe(Kind::Binary, &sha_hex(payload));
    v.depends = vec!["ripgrep".to_owned()];
    install_on(&m, "claude-code", "Claude Code", &v).expect("installed");
    let log = m.exec.log.borrow();
    let at = |needle: &str| {
        log.iter()
            .position(|l| l.contains(needle))
            .unwrap_or_else(|| panic!("{needle}: {log:?}"))
    };
    // Download and unpack as nobody; pack and install as root, in order.
    assert!(log[at("install -m 0755")].starts_with("setpriv --reuid "));
    // Only the app's own folder is handed to the unpacking account.
    let chown = &log[at("chown -R ")];
    assert!(
        chown.contains("/tree/opt/simurvan-vendor/claude-code ") && !chown.contains("/tree "),
        "{chown}"
    );
    let pack = &log[at("bsdtar -cf")];
    assert!(
        pack.starts_with("bsdtar -cf ")
            && pack.contains("--uid 0 --gid 0 --uname root --gname root")
            && pack.contains("--no-xattrs --no-acls --no-fflags"),
        "{pack}"
    );
    assert!(
        at(" curl ") < at("install -m")
            && at("install -m") < at("bsdtar -cf")
            && at("bsdtar -cf") < at("pacman -U")
    );
    assert!(log[at("pacman -U")].starts_with("pacman -U --noconfirm "));
    assert!(log[at("pacman -U")].ends_with("simurvan-vendor-claude-code-2.1.352-1-x86_64.pkg.tar"));
    let (info, link) = m.exec.packed.borrow().clone().expect("packed");
    assert_eq!(link, "/opt/simurvan-vendor/claude-code/claude");
    for line in [
        "pkgname = simurvan-vendor-claude-code\n",
        "pkgver = 2.1.352-1\n",
        "arch = x86_64\n",
        "license = LicenseRef-Anthropic-Commercial-Terms\n",
        "depend = ripgrep\n",
        "pkgdesc = Claude Code, downloaded from vendor.example\n",
    ] {
        assert!(info.contains(line), "{line}: {info}");
    }
    assert!(!tmp.path().join(WORK).join("claude-code").exists());
}

#[test]
fn an_appimage_is_read_where_its_squashfs_starts_and_never_run() {
    let mut head = vec![0u8; 4096];
    head[..4].copy_from_slice(b"\x7fELF");
    head[4] = 2;
    head[5] = 1;
    head[0x28..0x30].copy_from_slice(&1000u64.to_le_bytes());
    head[0x3A..0x3C].copy_from_slice(&64u16.to_le_bytes());
    head[0x3C..0x3E].copy_from_slice(&30u16.to_le_bytes());
    head[2920..2924].copy_from_slice(b"hsqs");
    assert_eq!(appimage_offset(&head), Ok(2920));
    head[2920] = b'x';
    assert!(appimage_offset(&head).is_err());
    assert!(appimage_offset(b"#!/bin/sh\n").is_err());
}

#[test]
fn unpacked_files_lose_setuid_and_a_deb_stays_in_a_desktop_apps_places() {
    let tmp = tempfile::tempdir().unwrap();
    let tree = tmp.path();
    let lib = tree.join("usr/lib/claude-desktop");
    std::fs::create_dir_all(&lib).unwrap();
    std::fs::create_dir_all(tree.join("usr/bin")).unwrap();
    std::fs::create_dir_all(tree.join("usr/share/lintian/overrides")).unwrap();
    std::fs::write(tree.join("usr/share/lintian/overrides/x"), "x").unwrap();
    let sandbox = lib.join("chrome-sandbox");
    std::fs::write(&sandbox, "x").unwrap();
    std::fs::set_permissions(&sandbox, std::fs::Permissions::from_mode(0o4755)).unwrap();
    std::fs::write(lib.join("claude-desktop"), "x").unwrap();
    std::os::unix::fs::symlink(
        "../lib/claude-desktop/claude-desktop",
        tree.join("usr/bin/claude-desktop"),
    )
    .unwrap();
    tidy(tree, Kind::Deb, "claude-desktop").expect("tidy");
    assert_eq!(
        std::fs::metadata(&sandbox).unwrap().permissions().mode() & 0o7777,
        0o755
    );
    assert!(!tree.join("usr/share/lintian").exists());

    // A file in /etc (a service, an apt source) is refused.
    std::fs::create_dir_all(tree.join("etc/apt")).unwrap();
    std::fs::write(tree.join("etc/apt/sources.list"), "x").unwrap();
    assert!(
        tidy(tree, Kind::Deb, "claude-desktop")
            .unwrap_err()
            .contains("etc/apt/sources.list")
    );
    std::fs::remove_dir_all(tree.join("etc")).unwrap();
    std::fs::create_dir_all(tree.join("usr/lib/systemd/system")).unwrap();
    std::fs::write(tree.join("usr/lib/systemd/system/x.service"), "x").unwrap();
    assert!(tidy(tree, Kind::Deb, "claude-desktop").is_err());
    std::fs::remove_dir_all(tree.join("usr/lib/systemd")).unwrap();

    // A link climbing out, or to a file the package does not have.
    std::os::unix::fs::symlink("../../../../etc/shadow", lib.join("out")).unwrap();
    assert!(
        tidy(tree, Kind::Deb, "claude-desktop")
            .unwrap_err()
            .contains("links outside")
    );
    std::fs::remove_file(lib.join("out")).unwrap();
    std::os::unix::fs::symlink("/etc/shadow", lib.join("abs")).unwrap();
    assert!(tidy(tree, Kind::Deb, "claude-desktop").is_err());
    std::fs::remove_file(lib.join("abs")).unwrap();
    std::os::unix::fs::symlink("/usr/lib/claude-desktop/claude-desktop", lib.join("own")).unwrap();
    assert!(
        tidy(tree, Kind::Deb, "claude-desktop").is_ok(),
        "an absolute link to its own file is fine"
    );
}

#[test]
fn an_appimages_own_menu_entry_starts_its_command() {
    let text = "[Desktop Entry]\nName=LM Studio\nExec=AppRun --no-sandbox %U\nTryExec=AppRun\nIcon=lm-studio\nType=Application\n";
    let out = desktop_entry(
        text,
        "lm-studio",
        "/opt/simurvan-vendor/lm-studio/lm-studio.png",
    );
    assert_eq!(
        out,
        "[Desktop Entry]\nName=LM Studio\nExec=lm-studio --no-sandbox %U\nIcon=/opt/simurvan-vendor/lm-studio/lm-studio.png\nType=Application\n"
    );
    let mut v = recipe(Kind::Appimage, &"a".repeat(64));
    v.desktop = Some(Desktop {
        file: "../x.desktop".to_owned(),
        icon: "x.png".to_owned(),
    });
    assert!(v.check("lm-studio").is_err());
    v.desktop = Some(Desktop {
        file: "x.desktop".to_owned(),
        icon: "x.png".to_owned(),
    });
    assert!(v.check("lm-studio").is_ok());
}

#[test]
fn a_machine_that_wants_signed_local_packages_is_told_so_before_the_download() {
    let payload = b"the vendor's claude";
    let v = recipe(Kind::Binary, &sha_hex(payload));
    for level in ["PackageRequired\nPackageTrustedOnly\n", "Required\n"] {
        let tmp = tempfile::tempdir().unwrap();
        let mut m = machine(tmp.path(), payload);
        m.exec.siglevel = Some(level.to_owned());
        let err = install_on(&m, "claude-code", "Claude Code", &v).unwrap_err();
        assert!(
            err.contains("LocalFileSigLevel")
                && err.contains("/etc/pacman.conf")
                && err.contains("nothing was installed"),
            "{err}"
        );
        let log = m.exec.log.borrow();
        assert_eq!(
            log.first().map(String::as_str),
            Some("pacman-conf LocalFileSigLevel")
        );
        assert!(!log.iter().any(|l| l.contains(" curl ")), "{log:?}");
    }
    // pacman-conf cannot say: pacman decides, with its own reason.
    let tmp = tempfile::tempdir().unwrap();
    let mut m = machine(tmp.path(), payload);
    m.exec.siglevel = None;
    install_on(&m, "claude-code", "Claude Code", &v).expect("installed");
    // pacman refusing the package is said so, not as an exit code alone.
    let tmp = tempfile::tempdir().unwrap();
    let mut m = machine(tmp.path(), payload);
    m.exec.pacman_code = 1;
    let err = install_on(&m, "claude-code", "Claude Code", &v).unwrap_err();
    assert!(
        err.contains("pacman refused") && err.contains("nothing was installed"),
        "{err}"
    );
    assert!(!tmp.path().join(WORK).join("claude-code").exists());
}

#[test]
fn a_download_left_as_a_link_is_refused_and_never_read() {
    let tmp = tempfile::tempdir().unwrap();
    let secret = tmp.path().join("shadow");
    std::fs::write(&secret, "root:secret").unwrap();
    let mut m = machine(tmp.path(), b"");
    m.exec.curl_link = Some(secret.clone());
    let v = recipe(Kind::Binary, &sha_hex(b"root:secret"));
    let err = install_on(&m, "claude-code", "Claude Code", &v).unwrap_err();
    assert!(
        err.contains("not a plain file") && err.contains("nothing was installed"),
        "{err}"
    );
    let log = m.exec.log.borrow();
    assert!(
        !log.iter()
            .any(|l| l.contains("install -m") || l.contains("bsdtar")),
        "{log:?}"
    );
}

#[test]
fn a_debs_usr_lib_is_only_its_own_folder() {
    let tmp = tempfile::tempdir().unwrap();
    let tree = tmp.path();
    std::fs::create_dir_all(tree.join("usr/lib/claude-desktop")).unwrap();
    std::fs::write(tree.join("usr/lib/claude-desktop/claude-desktop"), "x").unwrap();
    assert!(tidy(tree, Kind::Deb, "claude-desktop").is_ok());
    // A library on the loader's path, a PAM module, a GTK module: refused.
    for bad in [
        "usr/lib/libevil.so",
        "usr/lib/security/pam_x.so",
        "usr/lib/gtk-3.0/modules/x.so",
    ] {
        let p = tree.join(bad);
        std::fs::create_dir_all(p.parent().unwrap()).unwrap();
        std::fs::write(&p, "x").unwrap();
        let err = tidy(tree, Kind::Deb, "claude-desktop").unwrap_err();
        assert!(err.contains(bad), "{bad}: {err}");
        std::fs::remove_file(&p).unwrap();
    }
    // A relative link to a system file the package does not have.
    std::fs::create_dir_all(tree.join("usr/bin")).unwrap();
    std::os::unix::fs::symlink("../../etc/shadow", tree.join("usr/bin/x")).unwrap();
    assert!(
        tidy(tree, Kind::Deb, "claude-desktop")
            .unwrap_err()
            .contains("links outside")
    );
}

#[test]
fn a_link_in_an_apps_folder_stays_in_it_however_links_chain() {
    let tmp = tempfile::tempdir().unwrap();
    let tree = tmp.path();
    let own = tree.join(PREFIX).join("cursor-cli");
    let deep = own.join("d1/d2");
    std::fs::create_dir_all(&deep).unwrap();
    // To its own folder, or to a file it will have: fine.
    std::os::unix::fs::symlink("../..", deep.join("x")).unwrap();
    std::os::unix::fs::symlink("later.so", own.join("later")).unwrap();
    assert!(tidy(tree, Kind::Tar, "cursor-cli").is_ok());
    let refused = |name: &str, to: &str, at: &Path| {
        let l = at.join(name);
        std::os::unix::fs::symlink(to, &l).unwrap();
        let r = tidy(tree, Kind::Tar, "cursor-cli");
        std::fs::remove_file(&l).unwrap();
        assert!(
            r.as_ref().is_err_and(|e| e.contains("links outside")),
            "{name} -> {to}: {r:?}"
        );
    };
    refused("up", "..", &own);
    refused("sh", "/usr/bin/sh", &own);
    // Lexically inside (x/.. is d2), really out: x is the app's folder.
    refused("y", "x/../../..", &deep);
    // A loop is refused, not followed forever.
    refused("loop", "loop", &own);
}

#[test]
fn a_file_outside_the_apps_folder_is_refused_for_every_kind_but_a_deb() {
    let tmp = tempfile::tempdir().unwrap();
    let tree = tmp.path();
    std::fs::create_dir_all(tree.join(PREFIX).join("cursor-cli")).unwrap();
    std::fs::write(tree.join(PREFIX).join("cursor-cli/agent"), "x").unwrap();
    assert!(tidy(tree, Kind::Tar, "cursor-cli").is_ok());
    std::fs::create_dir_all(tree.join("etc/profile.d")).unwrap();
    std::fs::write(tree.join("etc/profile.d/x.sh"), "x").unwrap();
    let err = tidy(tree, Kind::Tar, "cursor-cli").unwrap_err();
    assert!(err.contains("etc/profile.d/x.sh"), "{err}");
}

#[test]
fn the_private_id_is_no_accounts() {
    let tmp = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(tmp.path().join("etc")).unwrap();
    let id = private_id(tmp.path()).expect("an id");
    assert!(id >= PRIVATE_IDS.0 && id <= PRIVATE_IDS.1);
    // One an account has is never given.
    let mut passwd = String::new();
    for u in PRIVATE_IDS.0..PRIVATE_IDS.0 + 4 {
        let _ = writeln!(passwd, "x{u}:x:{u}:{u}::/:/usr/bin/nologin");
    }
    std::fs::write(tmp.path().join("etc/passwd"), &passwd).unwrap();
    assert!(!id_taken(tmp.path(), PRIVATE_IDS.0 + 4).unwrap());
    assert!(id_taken(tmp.path(), PRIVATE_IDS.0 + 1).unwrap());
    // Nor one delegated to an account as a subordinate ID (subuid(5),
    // subgid(5)), which it could map into a user namespace.
    let first = PRIVATE_IDS.0 + 1000;
    std::fs::write(
        tmp.path().join("etc/subuid"),
        format!("saman:100000:65536\nbuilder:{first}:65536\n"),
    )
    .unwrap();
    assert!(id_taken(tmp.path(), first).unwrap());
    assert!(id_taken(tmp.path(), first + 65535).unwrap());
    assert!(!id_taken(tmp.path(), first + 65536).unwrap());
    assert!(!id_taken(tmp.path(), first - 1).unwrap());
    std::fs::write(
        tmp.path().join("etc/subgid"),
        format!("1000:{}:10\n", first + 70000),
    )
    .unwrap();
    assert!(id_taken(tmp.path(), first + 70005).unwrap());
    // A line that is not UTF-8 does not hide a later range or account.
    let mut bytes = b"# caf\xe9 \xff\n".to_vec();
    bytes.extend_from_slice(format!("late:{}:5\n", first + 90000).as_bytes());
    std::fs::write(tmp.path().join("etc/subuid"), &bytes).unwrap();
    assert!(id_taken(tmp.path(), first + 90002).unwrap());
    let mut bytes = b"caf\xe9:x:1:1::/:/bin/false\n".to_vec();
    bytes.extend_from_slice(format!("late:x:{0}:{0}::/:/bin/false\n", first + 95000).as_bytes());
    std::fs::write(tmp.path().join("etc/passwd"), &bytes).unwrap();
    assert!(id_taken(tmp.path(), first + 95000).unwrap());
    // Ranges as shadow reads them: hexadecimal and octal too (strtoul base 0).
    let hex = first + 0x20_0000;
    std::fs::write(
        tmp.path().join("etc/subuid"),
        format!("h:{hex:#x}:0x10\no:0{:o}:010\n", hex + 0x100),
    )
    .unwrap();
    assert!(id_taken(tmp.path(), hex + 0xf).unwrap());
    assert!(!id_taken(tmp.path(), hex + 0x10).unwrap());
    assert!(id_taken(tmp.path(), hex + 0x107).unwrap());
    assert!(!id_taken(tmp.path(), hex + 0x108).unwrap());
    // A range that cannot be read is never taken as free.
    std::fs::write(tmp.path().join("etc/subuid"), "bad:12z:5\n").unwrap();
    assert!(id_taken(tmp.path(), hex).unwrap_err().contains("subuid"));
    std::fs::write(tmp.path().join("etc/subuid"), "# none\n\n").unwrap();
    // A database that is there but cannot be read: an error, never "free".
    std::fs::remove_file(tmp.path().join("etc/subgid")).unwrap();
    std::fs::create_dir(tmp.path().join("etc/subgid")).unwrap();
    assert!(
        id_taken(tmp.path(), first + 99999)
            .unwrap_err()
            .contains("subgid")
    );
    assert!(
        private_id(tmp.path())
            .unwrap_err()
            .contains("nothing was installed")
    );
}

#[test]
fn the_package_is_usable_whatever_the_callers_umask() {
    // Unpacked under a umask of 077: everyone may read what its owner
    // reads and run what its owner runs; nobody else writes.
    let tmp = tempfile::tempdir().unwrap();
    let tree = tmp.path();
    let own = tree.join(PREFIX).join("cursor-cli");
    let sub = own.join("dist-package");
    std::fs::create_dir_all(&sub).unwrap();
    std::fs::write(sub.join("cursor-agent"), "x").unwrap();
    std::fs::write(sub.join("index.js"), "x").unwrap();
    let mode =
        |p: &Path, m: u32| std::fs::set_permissions(p, std::fs::Permissions::from_mode(m)).unwrap();
    mode(&sub.join("cursor-agent"), 0o700);
    mode(&sub.join("index.js"), 0o600);
    mode(&sub, 0o700);
    mode(&own, 0o700);
    tidy(tree, Kind::Tar, "cursor-cli").expect("tidy");
    let got = |p: &Path| std::fs::metadata(p).unwrap().permissions().mode() & 0o7777;
    assert_eq!(got(&sub.join("cursor-agent")), 0o755);
    assert_eq!(got(&sub.join("index.js")), 0o644);
    assert_eq!(got(&sub), 0o755);
    assert_eq!(got(&own), 0o755);
    assert_eq!(got(&tree.join("opt")), 0o755);

    // The folders root makes, and the cache folder, are 0755.
    let tmp = tempfile::tempdir().unwrap();
    let payload = b"the vendor's claude";
    let m = machine(tmp.path(), payload);
    let v = recipe(Kind::Binary, &sha_hex(payload));
    install_on(&m, "claude-code", "Claude Code", &v).expect("installed");
    let modes = m.exec.modes.borrow().clone();
    assert_eq!(modes.len(), 6, "{modes:?}");
    for (rel, mode) in &modes {
        assert_eq!(*mode, 0o755, "{rel}: {mode:o}");
    }
    assert_eq!(got(&tmp.path().join(WORK)), 0o755);
}

/// Run by [`the_unpacking_can_reach_the_apps_folder_under_umask_077`]
/// under that umask, never on its own.
#[test]
#[ignore = "run under umask 077 by the test below"]
fn under_umask_077_inner() {
    let tmp = tempfile::tempdir().unwrap();
    let payload = b"the vendor's claude";
    let m = machine(tmp.path(), payload);
    let v = recipe(Kind::Binary, &sha_hex(payload));
    install_on(&m, "claude-code", "Claude Code", &v).expect("installed");
    // The folders above the app's are root's and the unpacking's account
    // passes through them; the package's folders and files are usable.
    let up = m.exec.unpack_modes.borrow().clone();
    assert_eq!(up.len(), 4, "{up:?}");
    assert!(up.iter().all(|m| m & 0o011 == 0o011), "{up:?}");
    let modes = m.exec.modes.borrow().clone();
    assert_eq!(modes.len(), 6, "{modes:?}");
    assert!(modes.iter().all(|(_, m)| *m == 0o755), "{modes:?}");
}

#[test]
fn the_unpacking_can_reach_the_apps_folder_under_umask_077() {
    let exe = std::env::current_exe().unwrap();
    let out = std::process::Command::new("sh")
        .args([
            "-c",
            "umask 077 && exec \"$0\" --ignored --exact vendor::tests::under_umask_077_inner --test-threads 1",
        ])
        .arg(&exe)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{}{}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(String::from_utf8_lossy(&out.stdout).contains("1 passed"));
}

#[test]
fn subordinate_ids_from_a_source_that_cannot_be_read_stop_the_install() {
    let tmp = tempfile::tempdir().unwrap();
    std::fs::create_dir_all(tmp.path().join("etc")).unwrap();
    // No subid line, or files only: /etc/subuid and /etc/subgid are all.
    assert!(private_id(tmp.path()).is_ok());
    std::fs::write(
        tmp.path().join("etc/nsswitch.conf"),
        "passwd: files systemd\n# subid: sss\nsubid:   files\n",
    )
    .unwrap();
    assert!(private_id(tmp.path()).is_ok());
    // A plugin may delegate any ID, which nothing here can check.
    std::fs::write(
        tmp.path().join("etc/nsswitch.conf"),
        "passwd: files systemd\nsubid: sss\n",
    )
    .unwrap();
    let err = private_id(tmp.path()).unwrap_err();
    assert!(
        err.contains("nsswitch.conf")
            && err.contains("sss")
            && err.contains("nothing was installed"),
        "{err}"
    );
    // The key as shadow reads it: any case, after leading blanks.
    std::fs::write(tmp.path().join("etc/nsswitch.conf"), "  SUBID:\tsss\n").unwrap();
    assert!(private_id(tmp.path()).unwrap_err().contains("sss"));
    // A line that is not UTF-8 does not hide a later one.
    let mut bytes = b"# caf\xe9 \xff\n".to_vec();
    bytes.extend_from_slice(b"subid: sss\n");
    std::fs::write(tmp.path().join("etc/nsswitch.conf"), bytes).unwrap();
    assert!(private_id(tmp.path()).unwrap_err().contains("sss"));
    // A file that is there but cannot be read: refused, not taken as none.
    std::fs::remove_file(tmp.path().join("etc/nsswitch.conf")).unwrap();
    std::fs::create_dir(tmp.path().join("etc/nsswitch.conf")).unwrap();
    assert!(
        private_id(tmp.path())
            .unwrap_err()
            .contains("nsswitch.conf")
    );
}
