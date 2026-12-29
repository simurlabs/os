//! The vendor lane (ADR 0366): an app whose licence lets a person download
//! and use it but not let anyone else pass it on (Claude Code, Claude
//! Desktop, LM Studio, the Copilot and Cursor CLIs). Simurvan never hosts
//! or redistributes it. Its recipe in apps.json pins the vendor's own URL,
//! the version and the file's SHA-256 for each arch; `simurvan apps add`
//! downloads that file on the machine, refuses it unless its SHA-256 is
//! the pinned one, unpacks it, and makes it a pacman package on the spot,
//! so pacman owns every file and `simurvan apps remove` takes them all.
//!
//! Only what needs root runs as root: the download and the unpacking (all
//! that reads the network or parses the vendor's file) run as a user ID
//! of their own that no account and no other process has ([`private_id`];
//! setpriv, no new privileges), never `nobody`, whom other services run
//! as, in a folder made for it; root then takes the folder back, checks the checksum before anything is unpacked,
//! tidies the files, writes `.PKGINFO`, packs them and runs `pacman -U`. Nothing from the file runs at any step (an
//! `AppImage` is read with unsquashfs, never started; a .deb's maintainer
//! scripts are never run). Set-user-ID bits and extended attributes (file
//! capabilities) are taken off; every link stays inside the app.
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use simurvan_system::{Arch, Exec, Machine};
use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::io::Read as _;
use std::os::unix::fs::PermissionsExt as _;
use std::path::{Component, Path, PathBuf};

/// Where a vendor app's own files go: `/opt/simurvan-vendor/<id>/`.
pub const PREFIX: &str = "opt/simurvan-vendor";
/// Where the work is done, one folder per app, gone when it ends.
pub const WORK: &str = "var/cache/simurvan/vendor";
/// The user IDs the download and the unpacking may run as, one picked at
/// random each time: the range systemd's user ID ranges leave unused
/// (above its containers', below 2^31), so no account, service or
/// container is given one; [`id_taken`] checks the rest.
pub const PRIVATE_IDS: (u32, u32) = (1_879_048_192, 2_147_483_646);

/// The file at `rel` under `root` as text, read through lines that are
/// not UTF-8 (as shadow reads its databases line by line); `None` when it
/// is not there.
///
/// # Errors
///
/// When it is there but cannot be read.
fn read_db(root: &Path, rel: &str) -> Result<Option<String>, String> {
    match std::fs::read(root.join(rel)) {
        Ok(b) => Ok(Some(String::from_utf8_lossy(&b).into_owned())),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(e) => Err(format!("/{rel}: {e}")),
    }
}

/// A number of subuid(5)/subgid(5) as shadow reads it (`strtoul` with
/// base 0): `0x` hexadecimal, a leading `0` octal, else decimal.
fn shadow_number(v: &str) -> Option<u64> {
    let v = v.trim();
    let v = v.strip_prefix('+').unwrap_or(v);
    if let Some(h) = v.strip_prefix("0x").or_else(|| v.strip_prefix("0X")) {
        u64::from_str_radix(h, 16).ok()
    } else if v.len() > 1 && v.starts_with('0') {
        u64::from_str_radix(v.get(1..)?, 8).ok()
    } else {
        v.parse().ok()
    }
}

/// Whether an account or group of the machine at `root` has `id`, it is
/// delegated as a subordinate ID, or a process runs with it (any of its
/// real, effective, saved or file IDs). The ID is the install's alone for
/// its whole run: every vendor install holds the update lock, so no two
/// pick at once.
///
/// # Errors
///
/// When one of those databases is there but cannot be read: the ID is
/// never taken as free then.
pub fn id_taken(root: &Path, id: u32) -> Result<bool, String> {
    let want = id.to_string();
    let in_db = |file: &str, fields: &[usize]| -> Result<bool, String> {
        Ok(read_db(root, file)?.is_some_and(|t| {
            t.lines().any(|l| {
                let f: Vec<&str> = l.split(':').collect();
                fields.iter().any(|i| f.get(*i) == Some(&want.as_str()))
            })
        }))
    };
    if in_db("etc/passwd", &[2, 3])? || in_db("etc/group", &[2])? {
        return Ok(true);
    }
    // Delegated to an account as a subordinate ID (subuid(5), subgid(5):
    // `name:first:count`): it could map one into a user namespace.
    // A range that cannot be read is an error, never free.
    let delegated = |file: &str| -> Result<bool, String> {
        let Some(t) = read_db(root, file)? else {
            return Ok(false);
        };
        for l in t.lines() {
            let l = l.trim();
            if l.is_empty() || l.starts_with('#') {
                continue;
            }
            let f: Vec<&str> = l.split(':').collect();
            let (Some(first), Some(count)) = (
                f.get(1).and_then(|v| shadow_number(v)),
                f.get(2).and_then(|v| shadow_number(v)),
            ) else {
                return Err(format!("/{file}: a range that cannot be read: {l}"));
            };
            if (first..first.saturating_add(count)).contains(&u64::from(id)) {
                return Ok(true);
            }
        }
        Ok(false)
    };
    if delegated("etc/subuid")? || delegated("etc/subgid")? {
        return Ok(true);
    }
    let Ok(procs) = std::fs::read_dir(root.join("proc")) else {
        return Ok(false);
    };
    Ok(procs.filter_map(Result::ok).any(|p| {
        std::fs::read_to_string(p.path().join("status")).is_ok_and(|t| {
            t.lines()
                .filter(|l| l.starts_with("Uid:") || l.starts_with("Gid:"))
                .any(|l| l.split_whitespace().skip(1).any(|v| v == want))
        })
    }))
}

/// The source other than `files` that `subid:` in nsswitch.conf names,
/// if any: subuid(5) lets a plugin delegate subordinate IDs, which
/// [`id_taken`] cannot read. The key is read as shadow reads it (any
/// case, after leading blanks; a line need not be UTF-8). No file: none;
/// a file that cannot be read: `Err`, never taken as none.
fn subid_plugin(root: &Path) -> Result<Option<String>, String> {
    let p = root.join("etc/nsswitch.conf");
    let bytes = match std::fs::read(&p) {
        Ok(b) => b,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) => return Err(format!("/etc/nsswitch.conf: {e}")),
    };
    let text = String::from_utf8_lossy(&bytes);
    Ok(text
        .lines()
        .map(|l| l.split('#').next().unwrap_or_default().trim_start())
        .filter_map(|l| {
            l.get(..6)
                .filter(|k| k.eq_ignore_ascii_case("subid:"))
                .and_then(|_| l.get(6..))
        })
        .flat_map(str::split_whitespace)
        .find(|s| *s != "files")
        .map(str::to_owned))
}

/// A user ID of [`PRIVATE_IDS`] nothing on the machine at `root` has.
///
/// # Errors
///
/// When no random source can be read, or every try was taken.
pub fn private_id(root: &Path) -> Result<u32, String> {
    let plugin = subid_plugin(root).map_err(|e| {
        format!(
            "{e}: where subordinate user IDs come from cannot be read, so the ID the download \
             would run as cannot be checked; nothing was installed"
        )
    })?;
    if let Some(src) = plugin {
        return Err(format!(
            "subordinate user IDs come from \"{src}\" here (subid in /etc/nsswitch.conf), \
             which may delegate the ID the download would run as and cannot be checked, so \
             nothing was installed"
        ));
    }
    let span = u64::from(PRIVATE_IDS.1 - PRIVATE_IDS.0) + 1;
    let mut rnd = std::fs::File::open("/dev/urandom").map_err(|e| format!("/dev/urandom: {e}"))?;
    for _ in 0..16 {
        let mut b = [0u8; 8];
        rnd.read_exact(&mut b)
            .map_err(|e| format!("/dev/urandom: {e}"))?;
        let off = u32::try_from(u64::from_le_bytes(b) % span).unwrap_or(0);
        let id = PRIVATE_IDS.0 + off;
        let taken = id_taken(root, id).map_err(|e| {
            format!(
                "{e}: who has which user ID cannot be read, so no ID to download with can be \
                 checked; nothing was installed"
            )
        })?;
        if !taken {
            return Ok(id);
        }
    }
    Err("no free user ID to download and unpack with; nothing was installed".to_owned())
}

/// How the vendor ships its file.
#[derive(Debug, Clone, Copy, Deserialize, Serialize, PartialEq, Eq)]
#[serde(rename_all = "lowercase")]
pub enum Kind {
    /// One program (Claude Code).
    Binary,
    /// A tar archive, gzip, xz or zstd (the Copilot and Cursor CLIs).
    Tar,
    /// A .deb package (Claude Desktop): its files where it puts them,
    /// in the places a desktop app may use; its scripts never run.
    Deb,
    /// An `AppImage` (LM Studio): its squashfs read, the program never run.
    Appimage,
}

/// The vendor's file for one arch.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct VendorFile {
    pub url: String,
    pub sha256: String,
    /// The download's size in MB, for the row.
    pub mb: u32,
}

/// A vendor-lane recipe.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Vendor {
    /// The vendor's version this recipe pins.
    pub version: String,
    /// Its licence as pacman records it: always a `LicenseRef-` (a free
    /// licence is built into [simurvan] instead, never this lane).
    pub licence: String,
    /// The vendor's own page for it.
    pub page: String,
    pub kind: Kind,
    /// What the program needs from Arch's repositories to run: the made
    /// package's `depend` lines, so `pacman -U` brings them as
    /// dependencies and `pacman -Rns` takes them with it when nothing
    /// else needs them.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub depends: Vec<String>,
    /// By pacman's arch name.
    pub files: BTreeMap<String, VendorFile>,
    /// Commands put in /usr/bin, each a link to a file of the app's folder
    /// (a .deb brings its own).
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub bin: BTreeMap<String, String>,
    /// For an app whose file brings no menu entry where the desktop reads
    /// one (an AppImage): its own entry and icon inside its folder, put in
    /// /usr/share/applications pointing at its command (ADR 0366).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub desktop: Option<Desktop>,
}

/// An app's menu entry, inside its folder.
#[derive(Debug, Clone, Deserialize, Serialize, PartialEq, Eq)]
pub struct Desktop {
    pub file: String,
    pub icon: String,
}

/// The vendor's own desktop entry `text`, made to start `cmd` (with the
/// arguments it gave its own program) and show `icon`, and never to
/// try another program first.
pub fn desktop_entry(text: &str, cmd: &str, icon: &str) -> String {
    let mut out = String::new();
    let mut in_entry = false;
    for l in text.lines() {
        let t = l.trim();
        if t.starts_with('[') {
            in_entry = t == "[Desktop Entry]";
        }
        if in_entry && t.starts_with("TryExec=") {
            continue;
        }
        if t.starts_with("Exec=") {
            let args: Vec<&str> = t
                .trim_start_matches("Exec=")
                .split_whitespace()
                .skip(1)
                .collect();
            let _ = writeln!(
                out,
                "Exec={}",
                std::iter::once(cmd)
                    .chain(args)
                    .collect::<Vec<_>>()
                    .join(" ")
            );
        } else if in_entry && t.starts_with("Icon=") {
            let _ = writeln!(out, "Icon={icon}");
        } else {
            let _ = writeln!(out, "{l}");
        }
    }
    out
}

/// The pacman package a vendor app becomes.
pub fn package_name(id: &str) -> String {
    format!("simurvan-vendor-{id}")
}

fn is_hex64(s: &str) -> bool {
    s.len() == 64
        && s.chars()
            .all(|c| c.is_ascii_digit() || ('a'..='f').contains(&c))
}

/// A relative path inside the app's folder: no `..`, not absolute.
fn inside(p: &str) -> bool {
    !p.is_empty()
        && Path::new(p)
            .components()
            .all(|c| matches!(c, Component::Normal(_)))
}

impl Vendor {
    /// Whether the recipe can be followed safely.
    ///
    /// # Errors
    ///
    /// Says what is wrong with it.
    pub fn check(&self, id: &str) -> Result<(), String> {
        let bad = |why: &str| Err(format!("apps.json: {id}: vendor: {why}"));
        if self.version.is_empty()
            || !self
                .version
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || "._+".contains(c))
        {
            return bad("the version is no pacman version");
        }
        if !self.licence.starts_with("LicenseRef-") || self.licence.contains(char::is_whitespace) {
            return bad(
                "the vendor lane is for licences that forbid passing it on (LicenseRef-…); a free one is built into [simurvan]",
            );
        }
        if !self.page.starts_with("https://") {
            return bad("its page is not https");
        }
        if self.files.is_empty() {
            return bad("no file");
        }
        for (arch, f) in &self.files {
            if ![Arch::X86_64, Arch::Aarch64]
                .iter()
                .any(|a| a.name() == arch)
            {
                return bad(&format!("\"{arch}\" is no arch Simurvan is built for"));
            }
            if !f.url.starts_with("https://") || f.url.contains(char::is_whitespace) {
                return bad(&format!("the {arch} file is not one https URL"));
            }
            if !is_hex64(&f.sha256) {
                return bad(&format!(
                    "the {arch} SHA-256 is not 64 lowercase hex digits"
                ));
            }
        }
        if self.kind != Kind::Deb && self.bin.is_empty() {
            return bad("no command named in bin");
        }
        if self.kind == Kind::Binary && self.bin.len() != 1 {
            return bad("a binary is one command");
        }
        if let Some(d) = &self.desktop
            && (self.bin.is_empty()
                || !inside(&d.file)
                || !inside(&d.icon)
                || !d.file.ends_with(".desktop"))
        {
            return bad(
                "its desktop entry is not a .desktop file and an icon inside the app, with a command",
            );
        }
        for (cmd, target) in &self.bin {
            if cmd.is_empty()
                || !cmd
                    .chars()
                    .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || "-_.".contains(c))
                || cmd.starts_with('.')
            {
                return bad(&format!("\"{cmd}\" is no command name"));
            }
            if !inside(target) {
                return bad(&format!("{cmd}: \"{target}\" is not a path inside the app"));
            }
        }
        Ok(())
    }

    /// The file for `arch`, if the vendor ships one.
    pub fn file(&self, arch: Arch) -> Option<&VendorFile> {
        self.files.get(arch.name())
    }
}

/// The SHA-256 of the file at `p`, in lowercase hex.
///
/// # Errors
///
/// When it cannot be read.
pub fn sha256_of(p: &Path) -> Result<String, String> {
    let mut f = std::fs::File::open(p).map_err(|e| format!("{}: {e}", p.display()))?;
    let mut h = Sha256::new();
    let mut buf = vec![0u8; 1 << 20];
    loop {
        let n = f
            .read(&mut buf)
            .map_err(|e| format!("{}: {e}", p.display()))?;
        if n == 0 {
            break;
        }
        h.update(buf.get(..n).unwrap_or_default());
    }
    Ok(h.finalize().iter().fold(String::new(), |mut s, b| {
        let _ = write!(s, "{b:02x}");
        s
    }))
}

/// Where an `AppImage`'s squashfs starts: the end of its ELF runtime (the
/// section headers' end), where `hsqs` must be.
///
/// # Errors
///
/// When the file is no 64-bit little-endian ELF followed by a squashfs.
pub fn appimage_offset(head: &[u8]) -> Result<u64, String> {
    let no = || "the file is no AppImage (no ELF runtime followed by a squashfs)".to_owned();
    if head.get(..4) != Some(b"\x7fELF".as_slice())
        || head.get(4) != Some(&2)
        || head.get(5) != Some(&1)
    {
        return Err(no());
    }
    let u64_at = |o: usize| -> Option<u64> {
        head.get(o..o + 8)
            .and_then(|b| b.try_into().ok())
            .map(u64::from_le_bytes)
    };
    let u16_at = |o: usize| -> Option<u16> {
        head.get(o..o + 2)
            .and_then(|b| b.try_into().ok())
            .map(u16::from_le_bytes)
    };
    let (Some(shoff), Some(ent), Some(num)) = (u64_at(0x28), u16_at(0x3A), u16_at(0x3C)) else {
        return Err(no());
    };
    let off = shoff
        .checked_add(u64::from(ent) * u64::from(num))
        .ok_or_else(no)?;
    let at = usize::try_from(off).map_err(|_| no())?;
    if head.get(at..at + 4) != Some(b"hsqs".as_slice()) {
        return Err(no());
    }
    Ok(off)
}

/// The places a .deb's files may go: a desktop app's own. Anything else
/// (/etc, a service, a udev rule, /usr/local) is refused, so a vendor
/// file never changes the system beside its own app. Under `usr/lib`
/// only the app's own folder, `usr/lib/<id>/` ([`deb_place_ok`]): a file
/// straight in usr/lib is on the loader's path, and every other folder
/// there is read by something else (PAM's modules, GTK's, systemd's,
/// sysctl's, the initramfs hooks), so none is named one by one.
const DEB_ALLOWED: [&str; 7] = [
    "opt/",
    "usr/bin/",
    "usr/share/applications/",
    "usr/share/icons/",
    "usr/share/pixmaps/",
    "usr/share/doc/",
    "usr/share/metainfo/",
];
/// Left out of a .deb without a word: the packager's own bookkeeping.
const DEB_DROPPED: [&str; 2] = ["usr/share/lintian", "usr/share/doc-base"];

/// Whether a .deb's file at `rel` is in a place app `id` may use.
fn deb_place_ok(rel: &str, id: &str) -> bool {
    DEB_ALLOWED.iter().any(|a| rel.starts_with(a))
        || rel
            .strip_prefix("usr/lib/")
            .and_then(|r| r.strip_prefix(id))
            .is_some_and(|r| r.starts_with('/'))
}

/// Where the link at `link` (relative to `tree`) really leads once it is
/// installed with `tree` as `/`: each link met on the way followed as the
/// kernel would, inside `tree`. `None` when it climbs above `/` or loops.
fn resolve_in(tree: &Path, link: &Path) -> Option<PathBuf> {
    let mut at: Vec<std::ffi::OsString> = link
        .parent()
        .map(|p| {
            p.components()
                .filter_map(|c| match c {
                    Component::Normal(n) => Some(n.to_owned()),
                    _ => None,
                })
                .collect()
        })
        .unwrap_or_default();
    let mut todo: std::collections::VecDeque<std::ffi::OsString> =
        std::collections::VecDeque::new();
    let push_target = |todo: &mut std::collections::VecDeque<std::ffi::OsString>,
                       at: &mut Vec<std::ffi::OsString>,
                       t: &Path| {
        let mut parts: Vec<std::ffi::OsString> = Vec::new();
        for c in t.components() {
            match c {
                Component::RootDir => {
                    at.clear();
                    parts.clear();
                }
                Component::ParentDir => parts.push("..".into()),
                Component::Normal(n) => parts.push(n.to_owned()),
                _ => {}
            }
        }
        for p in parts.into_iter().rev() {
            todo.push_front(p);
        }
    };
    let first = std::fs::read_link(tree.join(link)).ok()?;
    push_target(&mut todo, &mut at, &first);
    let mut hops = 0;
    while let Some(c) = todo.pop_front() {
        if c == ".." {
            at.pop()?;
            continue;
        }
        at.push(c);
        let here: PathBuf = at.iter().collect();
        let is_link =
            std::fs::symlink_metadata(tree.join(&here)).is_ok_and(|m| m.file_type().is_symlink());
        if is_link {
            hops += 1;
            if hops > 40 {
                return None;
            }
            let t = std::fs::read_link(tree.join(&here)).ok()?;
            at.pop();
            push_target(&mut todo, &mut at, &t);
        }
    }
    Some(at.iter().collect())
}

fn rel_of(tree: &Path, p: &Path) -> String {
    p.strip_prefix(tree)
        .map(|r| r.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// Every path under `dir`, deepest last, links not followed.
fn walk(dir: &Path, out: &mut Vec<PathBuf>) -> Result<(), String> {
    let rd = std::fs::read_dir(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    for e in rd {
        let e = e.map_err(|e| format!("{}: {e}", dir.display()))?;
        let p = e.path();
        let t = e.file_type().map_err(|e| format!("{}: {e}", p.display()))?;
        out.push(p.clone());
        if t.is_dir() {
            walk(&p, out)?;
        }
    }
    Ok(())
}

/// Make the unpacked tree of app `id` safe to hand to pacman:
/// set-user-ID and set-group-ID bits off (Electron's chrome-sandbox runs
/// unprivileged with user namespaces, as Heroic does, ADR 0365); for a
/// .deb, the packager's bookkeeping dropped and anything outside a desktop
/// app's places refused. Every link, followed as the kernel would through
/// the links it meets, must lead inside the app: into its own folder
/// (`/opt/simurvan-vendor/<id>`), or for a .deb to a file the package
/// itself has.
///
/// # Errors
///
/// Names the path refused.
pub fn tidy(tree: &Path, kind: Kind, id: &str) -> Result<(), String> {
    let own = Path::new(PREFIX).join(id);
    if kind == Kind::Deb {
        for d in DEB_DROPPED {
            let p = tree.join(d);
            if p.exists() {
                std::fs::remove_dir_all(&p).map_err(|e| format!("{}: {e}", p.display()))?;
            }
        }
    }
    let mut all = Vec::new();
    walk(tree, &mut all)?;
    for p in &all {
        let rel = rel_of(tree, p);
        let meta = std::fs::symlink_metadata(p).map_err(|e| format!("{}: {e}", p.display()))?;
        let r = Path::new(&rel);
        if kind != Kind::Deb && !meta.is_dir() && !r.starts_with(&own) {
            return Err(format!(
                "the file brings {rel}, outside the app's folder; nothing was installed"
            ));
        }
        if kind == Kind::Deb && !meta.is_dir() && !deb_place_ok(&rel, id) {
            return Err(format!(
                "the package brings {rel}, outside the places a desktop app may use; nothing was installed"
            ));
        }
        if meta.file_type().is_symlink() {
            let target = std::fs::read_link(p).map_err(|e| format!("{}: {e}", p.display()))?;
            let to = resolve_in(tree, Path::new(&rel));
            let ok = to.as_ref().is_some_and(|t| {
                if kind == Kind::Deb {
                    std::fs::symlink_metadata(tree.join(t)).is_ok()
                } else {
                    t.starts_with(&own)
                }
            });
            if !ok {
                return Err(format!(
                    "{rel} links outside the app ({}); nothing was installed",
                    target.display()
                ));
            }
        } else {
            let mode = meta.permissions().mode() & 0o7777;
            let want = shared_mode(mode, meta.is_dir());
            if mode != want {
                std::fs::set_permissions(p, std::fs::Permissions::from_mode(want))
                    .map_err(|e| format!("{}: {e}", p.display()))?;
            }
        }
    }
    Ok(())
}

/// The mode a file of a system package has, from what its unpacking left
/// (under whatever umask root had): set-user-ID, set-group-ID and sticky
/// bits off; everyone may read what the owner reads and run what the
/// owner runs (a folder: enter it); only the owner writes.
fn shared_mode(mode: u32, dir: bool) -> u32 {
    let u = (mode >> 6) & 0o7;
    let u = if dir { u | 0o5 } else { u };
    let go = u & 0o5;
    (u << 6) | (go << 3) | go
}

/// `rel`'s folders under `tree` made, each 0755 whatever the umask.
fn dirs_0755(tree: &Path, rel: &str) -> Result<PathBuf, String> {
    let mut at = tree.to_path_buf();
    for c in Path::new(rel).components() {
        at.push(c);
        if !at.is_dir() {
            std::fs::create_dir(&at).map_err(|e| format!("{}: {e}", at.display()))?;
        }
        std::fs::set_permissions(&at, std::fs::Permissions::from_mode(0o755))
            .map_err(|e| format!("{}: {e}", at.display()))?;
    }
    Ok(at)
}

/// The `.PKGINFO` pacman reads for the package made of `id`.
pub fn pkginfo(id: &str, title: &str, v: &Vendor, arch: Arch, size: u64, now: u64) -> String {
    let host = v
        .file(arch)
        .and_then(|f| f.url.strip_prefix("https://"))
        .and_then(|u| u.split('/').next())
        .unwrap_or("the vendor");
    let mut t = format!(
        "# Made on this machine by `simurvan apps add {id}` (ADR 0366) from\n\
         # the vendor's own file, its SHA-256 checked; never redistributed.\n\
         pkgname = {name}\n\
         pkgbase = {name}\n\
         pkgver = {ver}-1\n\
         pkgdesc = {title}, downloaded from {host}\n\
         url = {page}\n\
         builddate = {now}\n\
         packager = Simurvan vendor lane (this machine)\n\
         size = {size}\n\
         arch = {arch}\n\
         license = {licence}\n",
        name = package_name(id),
        ver = v.version,
        page = v.page,
        arch = arch.name(),
        licence = v.licence,
    );
    for d in &v.depends {
        let _ = writeln!(t, "depend = {d}");
    }
    t
}

fn bytes_in(tree: &Path) -> u64 {
    let mut all = Vec::new();
    if walk(tree, &mut all).is_err() {
        return 0;
    }
    all.iter()
        .filter_map(|p| std::fs::symlink_metadata(p).ok())
        .filter(std::fs::Metadata::is_file)
        .map(|m| m.len())
        .sum()
}

/// Whether this machine's pacman takes only signed local packages
/// (`LocalFileSigLevel = Required`): a package made here is unsigned, so
/// pacman would refuse it. `false` when pacman-conf cannot say; pacman
/// then decides, with its own reason.
fn local_files_signed_only<E: Exec>(m: &Machine<E>) -> bool {
    m.exec
        .output("pacman-conf", &["LocalFileSigLevel"])
        .is_ok_and(|o| {
            o.split_whitespace()
                .any(|t| t == "Required" || t == "PackageRequired")
        })
}

/// The download `from` (in a folder of the download's account) copied into a new file
/// of root's at `to`, readable by root only: opened without following a
/// link (`O_NOFOLLOW`, `O_NONBLOCK` for a pipe) and refused unless it is a
/// plain file, so nothing left there makes root read another file.
fn copy_plain(from: &Path, to: &Path) -> Result<(), String> {
    use std::os::unix::fs::OpenOptionsExt as _;
    let refuse = || {
        format!(
            "the download at {} is not a plain file; nothing was installed",
            from.display()
        )
    };
    let mut src = std::fs::OpenOptions::new()
        .read(true)
        .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
        .open(from)
        .map_err(|_| refuse())?;
    if !src.metadata().is_ok_and(|m| m.is_file()) {
        return Err(refuse());
    }
    let mut dst = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(to)
        .map_err(|e| format!("{}: {e}", to.display()))?;
    std::io::copy(&mut src, &mut dst).map_err(|e| format!("{}: {e}", from.display()))?;
    Ok(())
}

/// The largest download curl takes for a file pinned at `mb` MB: a
/// quarter more and 16 MiB, so a server cannot fill /var/cache.
fn max_bytes(mb: u32) -> u64 {
    (u64::from(mb) + u64::from(mb) / 4 + 16) * 1024 * 1024
}

/// `args` run as user and group `uid`, no other group, never gaining a
/// privilege.
fn as_private<E: Exec>(m: &Machine<E>, uid: u32, args: &[&str]) -> Result<(), String> {
    let id = uid.to_string();
    let mut all = vec![
        "--reuid",
        id.as_str(),
        "--regid",
        id.as_str(),
        "--clear-groups",
        "--no-new-privs",
        "--",
    ];
    all.extend_from_slice(args);
    run(m, "setpriv", &all)
}

fn run<E: Exec>(m: &Machine<E>, cmd: &str, args: &[&str]) -> Result<(), String> {
    match m.exec.live(cmd, args) {
        Ok(0) => Ok(()),
        Ok(code) => Err(format!(
            "{cmd} {}: exit {code}",
            args.last().copied().unwrap_or_default()
        )),
        Err(e) => Err(format!("{cmd}: {e}")),
    }
}

fn s(p: &Path) -> String {
    p.to_string_lossy().into_owned()
}

/// Download, check, unpack, pack and install `id`'s vendor file on `m`.
/// The caller holds the update lock. The work folder is gone afterwards,
/// whatever happened.
///
/// # Errors
///
/// Says what stopped it; nothing is installed then. A file whose SHA-256
/// is not the pinned one is refused before anything is unpacked.
pub fn install_on<E: Exec>(
    m: &Machine<E>,
    id: &str,
    title: &str,
    v: &Vendor,
) -> Result<(), String> {
    let Some(file) = v.file(m.arch) else {
        return Err(format!("{title} has no file for {}", m.arch.name()));
    };
    if local_files_signed_only(m) {
        return Err(format!(
            "{title} is made into a package on this machine, which cannot be signed, and this \
             machine's pacman takes only signed local packages (LocalFileSigLevel = Required in \
             /etc/pacman.conf), so nothing was installed. Set LocalFileSigLevel = Optional \
             there to allow it."
        ));
    }
    let work = m.root.join(WORK).join(id);
    let result = build_and_install(m, id, title, v, file, &work);
    let _ = std::fs::remove_dir_all(&work);
    result
}

fn build_and_install<E: Exec>(
    m: &Machine<E>,
    id: &str,
    title: &str,
    v: &Vendor,
    file: &VendorFile,
    work: &Path,
) -> Result<(), String> {
    let uid = private_id(&m.root)?;
    let (tree, own, unpack, dl) = fetch_checked(m, uid, id, title, v, file, work)?;
    unpack_private(m, uid, title, v, &tree, &own, &unpack, &dl)?;
    pack_and_install(m, id, title, v, work, &tree, &own, &unpack)
}

/// The work folder made, the vendor's file downloaded as `uid`, copied
/// into root's and checked against its pin: (tree, the app's folder in
/// it, the unpack folder, the checked file).
#[allow(clippy::too_many_arguments)]
fn fetch_checked<E: Exec>(
    m: &Machine<E>,
    uid: u32,
    id: &str,
    title: &str,
    v: &Vendor,
    file: &VendorFile,
    work: &Path,
) -> Result<(PathBuf, PathBuf, PathBuf, PathBuf), String> {
    let _ = std::fs::remove_dir_all(work);
    // The cache folders every install enters: 0755 whatever the umask.
    dirs_0755(&m.root, WORK)?;
    let tree = work.join("tree");
    let unpack = work.join("unpack");
    let fetch = work.join("fetch");
    // 0755 whatever the umask: the unpacking's account passes through
    // root's folders above the app's own to reach it.
    let own = dirs_0755(&m.root, &format!("{WORK}/{id}/tree/{PREFIX}/{id}"))?;
    for d in [&unpack, &fetch] {
        std::fs::create_dir_all(d).map_err(|e| format!("{}: {e}", d.display()))?;
    }
    // The work folder is root's; `uid` gets only the folders it writes:
    // a .deb's files are unpacked where they go in the tree, every other
    // kind's only into the app's own folder.
    std::fs::set_permissions(work, std::fs::Permissions::from_mode(0o711))
        .map_err(|e| format!("{}: {e}", work.display()))?;
    let owner = format!("{uid}:{uid}");
    let writes = if v.kind == Kind::Deb { &tree } else { &own };
    run(
        m,
        "chown",
        &["-R", &owner, &s(&fetch), &s(writes), &s(&unpack)],
    )?;
    let fetched = fetch.join("file");
    say!("Downloading {title} {} from the vendor", v.version);
    let max = max_bytes(file.mb).to_string();
    as_private(
        m,
        uid,
        &[
            "curl",
            // First, so no curlrc is read.
            "-q",
            "--fail",
            "--location",
            "--proto",
            "=https",
            "--proto-redir",
            "=https",
            "--tlsv1.2",
            // A server that stops sending ends it (the update lock is
            // held); no total limit, LM Studio's file is over 1 GB.
            "--connect-timeout",
            "30",
            "--speed-limit",
            "1024",
            "--speed-time",
            "60",
            "--silent",
            "--show-error",
            "--max-filesize",
            &max,
            "--output",
            &s(&fetched),
            &file.url,
        ],
    )
    .map_err(|e| {
        format!(
            "{title} could not be downloaded from {} ({e}); nothing was installed",
            file.url
        )
    })?;
    // Copied into a file of root's before the check, so nothing the
    // download's account still holds open can change what was checked.
    let dl = work.join("download");
    copy_plain(&fetched, &dl).map_err(|e| format!("{title}: {e}"))?;
    let _ = std::fs::remove_dir_all(&fetch);
    let got = sha256_of(&dl)?;
    if got != file.sha256 {
        return Err(format!(
            "{title}: the file from {} is not the one Simurvan pinned for version {} \
             (SHA-256 {got}, pinned {}), so it was refused and nothing was installed. \
             The vendor changed the file without a new version; the recipe needs a bump.",
            file.url, v.version, file.sha256
        ));
    }
    // Only the checked file is readable by `uid`, which unpacks it.
    std::fs::set_permissions(&dl, std::fs::Permissions::from_mode(0o644))
        .map_err(|e| format!("{}: {e}", dl.display()))?;
    Ok((tree, own, unpack, dl))
}

/// The checked file unpacked as `uid`, nothing from it run.
#[allow(clippy::too_many_arguments)]
fn unpack_private<E: Exec>(
    m: &Machine<E>,
    uid: u32,
    title: &str,
    v: &Vendor,
    tree: &Path,
    own: &Path,
    unpack: &Path,
    dl: &Path,
) -> Result<(), String> {
    match v.kind {
        Kind::Binary => {
            let target = v.bin.values().next().map_or("", String::as_str);
            as_private(
                m,
                uid,
                &["install", "-m", "0755", &s(dl), &s(&own.join(target))],
            )?;
        }
        Kind::Tar => as_private(m, uid, &["bsdtar", "-xf", &s(dl), "-C", &s(own)])?,
        Kind::Deb => {
            as_private(m, uid, &["bsdtar", "-xf", &s(dl), "-C", &s(unpack)])?;
            let data = std::fs::read_dir(unpack)
                .map_err(|e| format!("{}: {e}", unpack.display()))?
                .filter_map(Result::ok)
                .map(|e| e.path())
                .find(|p| {
                    p.file_name()
                        .is_some_and(|n| n.to_string_lossy().starts_with("data.tar"))
                })
                .ok_or_else(|| {
                    format!("{title}: the .deb has no data.tar; nothing was installed")
                })?;
            as_private(m, uid, &["bsdtar", "-xf", &s(&data), "-C", &s(tree)])?;
            let _ = std::fs::remove_dir(own);
            let _ = std::fs::remove_dir(tree.join(PREFIX));
            let _ = std::fs::remove_dir(tree.join("opt"));
        }
        Kind::Appimage => {
            let mut head = vec![0u8; 1 << 22];
            let n = std::fs::File::open(dl)
                .and_then(|mut f| f.read(&mut head))
                .map_err(|e| format!("{}: {e}", dl.display()))?;
            head.truncate(n);
            let off = appimage_offset(&head)
                .map_err(|e| format!("{title}: {e}; nothing was installed"))?;
            as_private(
                m,
                uid,
                &[
                    "unsquashfs",
                    "-quiet",
                    "-no-progress",
                    "-no-xattrs",
                    "-force",
                    "-offset",
                    &off.to_string(),
                    "-dest",
                    &s(own),
                    &s(dl),
                ],
            )?;
        }
    }
    Ok(())
}

/// The files taken back by root, tidied, linked, described and packed as
/// root's, then installed with `pacman -U`.
#[allow(clippy::too_many_arguments)]
fn pack_and_install<E: Exec>(
    m: &Machine<E>,
    id: &str,
    title: &str,
    v: &Vendor,
    work: &Path,
    tree: &Path,
    own: &Path,
    unpack: &Path,
) -> Result<(), String> {
    // The unpacked files taken back before root reads them. Their account
    // was this install's alone and its programs have ended, so nothing
    // holds one open or adds one from here on.
    run(m, "chown", &["-R", "root:root", &s(tree), &s(unpack)])?;
    tidy(tree, v.kind, id).map_err(|e| format!("{title}: {e}"))?;
    if !v.bin.is_empty() {
        let bin = dirs_0755(tree, "usr/bin")?;
        for (cmd, target) in &v.bin {
            if std::fs::symlink_metadata(own.join(target)).is_err() {
                return Err(format!(
                    "{title}: the recipe's {cmd} is {target}, which the vendor's file does not have; nothing was installed"
                ));
            }
            let link = bin.join(cmd);
            let to = Path::new("/").join(PREFIX).join(id).join(target);
            std::os::unix::fs::symlink(&to, &link)
                .map_err(|e| format!("{}: {e}", link.display()))?;
        }
    }
    if let Some(d) = &v.desktop {
        let entry = own.join(&d.file);
        let meta = std::fs::symlink_metadata(&entry);
        if !meta.as_ref().is_ok_and(std::fs::Metadata::is_file) {
            return Err(format!(
                "{title}: the vendor's file has no {}; nothing was installed",
                d.file
            ));
        }
        let text =
            std::fs::read_to_string(&entry).map_err(|e| format!("{}: {e}", entry.display()))?;
        let cmd = v.bin.keys().next().map_or("", String::as_str);
        let icon = Path::new("/").join(PREFIX).join(id).join(&d.icon);
        let apps = dirs_0755(tree, "usr/share/applications")?;
        let out = apps.join(format!("{}.desktop", package_name(id)));
        std::fs::write(&out, desktop_entry(&text, cmd, &s(&icon)))
            .map_err(|e| format!("{}: {e}", apps.display()))?;
        std::fs::set_permissions(&out, std::fs::Permissions::from_mode(0o644))
            .map_err(|e| format!("{}: {e}", out.display()))?;
    }
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |d| d.as_secs());
    let info = pkginfo(id, title, v, m.arch, bytes_in(tree), now);
    std::fs::write(tree.join(".PKGINFO"), info).map_err(|e| format!("{}: {e}", tree.display()))?;
    let mut tops: Vec<String> = std::fs::read_dir(tree)
        .map_err(|e| format!("{}: {e}", tree.display()))?
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| n != ".PKGINFO")
        .collect();
    tops.sort();
    let pkg = work.join(format!(
        "{}-{}-1-{}.pkg.tar",
        package_name(id),
        v.version,
        m.arch.name()
    ));
    let mut args = vec![
        "bsdtar".to_owned(),
        "-cf".to_owned(),
        s(&pkg),
        "--uid".to_owned(),
        "0".to_owned(),
        "--gid".to_owned(),
        "0".to_owned(),
        "--uname".to_owned(),
        "root".to_owned(),
        "--gname".to_owned(),
        "root".to_owned(),
        // No file capabilities, ACLs or flags reach pacman.
        "--no-xattrs".to_owned(),
        "--no-acls".to_owned(),
        "--no-fflags".to_owned(),
        "-C".to_owned(),
        s(tree),
        ".PKGINFO".to_owned(),
    ];
    args.extend(tops);
    // Packing only reads the finished files (bsdtar follows no link when
    // it writes), so it runs as root on files root now owns.
    let refs: Vec<&str> = args.iter().skip(1).map(String::as_str).collect();
    run(m, "bsdtar", &refs)?;
    say!("Installing {title}");
    run(m, "pacman", &["-U", "--noconfirm", &s(&pkg)]).map_err(|e| {
        format!(
            "pacman refused {title}'s package ({e}; its reason is above), so nothing was \
             installed. A package made on this machine is unsigned: a pacman.conf with \
             LocalFileSigLevel = Required refuses it."
        )
    })
}

#[cfg(test)]
#[path = "vendor_tests.rs"]
mod tests;
