//! Typed model, parser and validator for `system.toml`, the single file
//! that describes a Simurvan machine.
//!
//! Loading is split in two stages on purpose:
//!
//! 1. **Parse** ([`SystemConfig::from_toml_str`]): syntax and shape. Unknown
//!    keys are rejected so a typo never silently turns into a default.
//! 2. **Validate** ([`SystemConfig::validate`]): semantic rules that a parser
//!    cannot express (ranges, duplicates, cross-field rules). Validation never
//!    stops at the first problem; it returns every [`Diagnostic`] so the user
//!    can fix the whole file in one pass.
//!
//! [`load`] runs both stages and is what callers should normally use.

mod model;
mod validate;

pub use model::{
    Appearance, Apps, Channel, Keybindings, Modifier, Project, System, SystemConfig, Update,
};
pub use validate::{Diagnostic, OwnThemes, Severity};

use std::path::{Path, PathBuf};

/// The schema version this build understands.
pub const SCHEMA_VERSION: u32 = 1;

/// The example configuration shipped with Simurvan. It is guaranteed by a
/// test to parse and validate without errors.
pub const EXAMPLE: &str = include_str!("../../../config/system.example.toml");

/// Errors that stop a config from being loaded at all.
#[derive(Debug, thiserror::Error)]
pub enum ConfigError {
    #[error("could not read {path}: {source}")]
    Io {
        path: PathBuf,
        #[source]
        source: std::io::Error,
    },
    #[error("{path}: {source}")]
    Parse {
        path: PathBuf,
        #[source]
        source: Box<toml::de::Error>,
    },
    #[error("{path}: {} error(s) found", .diagnostics.iter().filter(|d| d.severity == Severity::Error).count())]
    Invalid {
        path: PathBuf,
        diagnostics: Vec<Diagnostic>,
    },
}

/// A file [`load_owned`] would not use. `why` names what is wrong in
/// words of this crate's own and never holds text of the file (ADR 0096):
/// the reader may be root, and its messages go to the journal.
#[derive(Debug, thiserror::Error)]
#[error("{path}: not used: {why}")]
pub struct Refused {
    pub path: PathBuf,
    pub why: String,
}

/// The machine's own system.toml: the only one root reads when no person
/// is behind the command (root's services: hardware-later, apps-online,
/// the display fallback). ADR 0096.
pub const MACHINE_PATH: &str = "/etc/simurvan/system.toml";

/// The largest system.toml [`load_owned`] reads. A real one is a few KiB.
pub const MAX_BYTES: u64 = 256 * 1024;

/// Read, parse and validate a system.toml that must belong to `uid`, for a
/// reader that may be more privileged than its owner (root under `sudo`,
/// root's services). `Ok(None)` when there is no file.
///
/// The last component is opened without following a link (`O_NOFOLLOW`)
/// and without waiting (`O_NONBLOCK`, so a FIFO never hangs the reader);
/// the file must be a regular file owned by `uid` and at most
/// [`MAX_BYTES`]. A link is followed only when every link on the way is
/// `uid`'s and it ends at a regular file of `uid` (ADR 0149): a dotfile
/// manager's link works, one to anyone else's file does not. Whatever is
/// wrong is a [`Refused`] that never quotes the file: no toml source
/// line, no value.
///
/// # Errors
/// [`Refused`] for a link of another account or to anything but a regular
/// file of `uid`, a file that is not regular, owned
/// by another account, too large, not UTF-8, not valid toml or not a valid
/// system.toml, or that cannot be opened or read.
pub fn load_owned(path: &Path, uid: u32) -> Result<Option<Loaded>, Refused> {
    use std::io::Read as _;
    use std::os::unix::fs::{MetadataExt as _, OpenOptionsExt as _};
    let refused = |why: String| Refused {
        path: path.to_path_buf(),
        why,
    };
    let open = |p: &Path| {
        std::fs::OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NOFOLLOW | libc::O_NONBLOCK | libc::O_CLOEXEC)
            .open(p)
    };
    // A link `uid` made (stow, chezmoi; ADR 0149) is followed to a regular
    // file `uid` owns. Whatever else is at its end gets one answer, so a
    // link cannot ask root whether a path it cannot read exists.
    let not_own = || {
        refused(format!(
            "it is a symbolic link to no regular file of uid {uid}"
        ))
    };
    let (file, via_link) = match open(path) {
        Ok(f) => (f, false),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(e) if e.raw_os_error() == Some(libc::ELOOP) => {
            let target = own_link_target(path, uid)
                .ok_or_else(|| refused(format!("it is a symbolic link not made by uid {uid}")))?;
            (open(&target).map_err(|_| not_own())?, true)
        }
        Err(e) => return Err(refused(format!("it cannot be opened ({e})"))),
    };
    let meta = file
        .metadata()
        .map_err(|e| refused(format!("it cannot be examined ({e})")))?;
    if via_link && !(meta.file_type().is_file() && meta.uid() == uid) {
        return Err(not_own());
    }
    if !meta.file_type().is_file() {
        return Err(refused("it is not a regular file".into()));
    }
    if meta.uid() != uid {
        return Err(refused(format!(
            "it belongs to uid {}, not to uid {uid}",
            meta.uid()
        )));
    }
    let too_big = || refused(format!("it is larger than {MAX_BYTES} bytes"));
    if meta.len() > MAX_BYTES {
        return Err(too_big());
    }
    let mut bytes = Vec::new();
    file.take(MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|e| refused(format!("it cannot be read ({e})")))?;
    if bytes.len() as u64 > MAX_BYTES {
        return Err(too_big());
    }
    let text = String::from_utf8(bytes).map_err(|_| refused("it is not UTF-8 text".into()))?;
    let config = SystemConfig::from_toml_str(&text).map_err(|e| {
        refused(match e.span() {
            Some(s) => format!(
                "line {} is not valid system.toml",
                text.bytes().take(s.start).filter(|b| *b == b'\n').count() + 1
            ),
            None => "it is not valid system.toml".into(),
        })
    })?;
    let diagnostics = config.validate_with(validate::OwnThemes::OwnedBy(path, uid));
    let errors = diagnostics
        .iter()
        .filter(|d| d.severity == Severity::Error)
        .count();
    if errors > 0 {
        return Err(refused(format!("{errors} setting(s) in it are not valid")));
    }
    Ok(Some(Loaded {
        config,
        warnings: diagnostics,
    }))
}

/// Where the link at `path` finally points, when every link on the way
/// belongs to `uid` (ADR 0149); `None` at the first link of another
/// account, or after 40 links (the kernel's MAXSYMLINKS). The path it
/// returns is opened with `O_NOFOLLOW` and owner-checked by the caller, so
/// a link swapped after this read still reaches only `uid`'s own file.
fn own_link_target(path: &Path, uid: u32) -> Option<PathBuf> {
    use std::os::unix::fs::MetadataExt as _;
    let mut p = path.to_path_buf();
    for _ in 0..40 {
        // A dangling end is returned too: its open fails like any end
        // that is not `uid`'s own file.
        let Ok(m) = std::fs::symlink_metadata(&p) else {
            return Some(p);
        };
        if !m.file_type().is_symlink() {
            return Some(p);
        }
        if m.uid() != uid {
            return None;
        }
        let target = std::fs::read_link(&p).ok()?;
        p = match p.parent() {
            Some(dir) if target.is_relative() => dir.join(target),
            _ => target,
        };
    }
    None
}

/// `passwd` (an `/etc/passwd` text) with `user`'s line added from
/// `lookup` when the file does not list them (audit RX-CL-13): an account
/// from systemd-homed, LDAP or SSSD is only known to the name service, so
/// under `sudo` their own file was silently passed over.
pub fn with_account(
    mut passwd: String,
    user: Option<&str>,
    lookup: impl FnOnce(&str) -> Option<String>,
) -> String {
    let Some(user) = user.filter(|u| *u != "root") else {
        return passwd;
    };
    if uid_of(&passwd, user).is_some() {
        return passwd;
    }
    if let Some(line) = lookup(user).filter(|l| uid_of(l, user).is_some()) {
        if !passwd.is_empty() && !passwd.ends_with('\n') {
            passwd.push('\n');
        }
        passwd.push_str(line.trim_end());
        passwd.push('\n');
    }
    passwd
}

/// `user`'s line from the name service, as `getent passwd` prints it.
pub fn name_service_entry(user: &str) -> Option<String> {
    let out = std::process::Command::new("getent")
        .args(["passwd", "--", user])
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()?;
    out.status
        .success()
        .then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// `/etc/passwd` with `user` added from the name service when the file
/// does not list them ([`with_account`]).
pub fn passwd_for(user: Option<&str>) -> String {
    let file = std::fs::read_to_string("/etc/passwd").unwrap_or_default();
    with_account(file, user, name_service_entry)
}

/// The uid of `user` from an `/etc/passwd`-format text.
pub fn uid_of(passwd: &str, user: &str) -> Option<u32> {
    passwd.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        if f.len() >= 7 && f[0] == user {
            f[2].parse().ok()
        } else {
            None
        }
    })
}

/// A config that parsed and has no validation errors. Warnings are kept so
/// callers can show them.
#[derive(Debug, Clone)]
pub struct Loaded {
    pub config: SystemConfig,
    pub warnings: Vec<Diagnostic>,
}

impl SystemConfig {
    /// Parse a TOML document. Does not validate.
    ///
    /// # Errors
    /// Returns the TOML error when the document is malformed, has the wrong
    /// shape, or contains unknown keys.
    pub fn from_toml_str(input: &str) -> Result<Self, toml::de::Error> {
        let mut config: Self = toml::from_str(input)?;
        // A theme's earlier name (ADR 0231) is read as its name now.
        config.appearance.theme = simurvan_theme::canonical(&config.appearance.theme).to_string();
        Ok(config)
    }
}

/// Read, parse and validate a config file.
///
/// # Errors
/// Fails on I/O errors, parse errors, or any validation diagnostic of
/// [`Severity::Error`].
pub fn load(path: &Path) -> Result<Loaded, ConfigError> {
    let text = std::fs::read_to_string(path).map_err(|source| ConfigError::Io {
        path: path.to_path_buf(),
        source,
    })?;
    load_str(&text, path)
}

/// Like [`load`] but from an in-memory string; `path` is used for messages.
///
/// # Errors
/// See [`load`].
pub fn load_str(text: &str, path: &Path) -> Result<Loaded, ConfigError> {
    let config = SystemConfig::from_toml_str(text).map_err(|source| ConfigError::Parse {
        path: path.to_path_buf(),
        source: Box::new(source),
    })?;
    let diagnostics = config.validate_with(validate::OwnThemes::Beside(path));
    if diagnostics.iter().any(|d| d.severity == Severity::Error) {
        return Err(ConfigError::Invalid {
            path: path.to_path_buf(),
            diagnostics,
        });
    }
    Ok(Loaded {
        config,
        warnings: diagnostics,
    })
}

/// The default location: `$XDG_CONFIG_HOME/simurvan/system.toml`, falling back
/// to `$HOME/.config/simurvan/system.toml`. Returns `None` when neither
/// variable is set to an absolute path.
pub fn default_path() -> Option<PathBuf> {
    default_path_from(
        std::env::var_os("XDG_CONFIG_HOME").map(PathBuf::from),
        std::env::var_os("HOME").map(PathBuf::from),
    )
}

/// Expand a leading `~/` (the only form `system.toml` allows besides
/// absolute paths) against `home`. Other paths are returned unchanged.
/// Programs that take the path later (git, the terminal) never see `~`,
/// which no shell is there to expand.
pub fn expand_home(path: &std::path::Path, home: Option<&std::path::Path>) -> PathBuf {
    match (path.strip_prefix("~"), home) {
        (Ok(rest), Some(h)) if h.is_absolute() => h.join(rest),
        _ => path.to_owned(),
    }
}

/// The home directory of `user` from an `/etc/passwd`-format text.
pub fn home_of(passwd: &str, user: &str) -> Option<PathBuf> {
    passwd.lines().find_map(|l| {
        let f: Vec<&str> = l.split(':').collect();
        (f.len() >= 7 && f[0] == user && f[5].starts_with('/')).then(|| PathBuf::from(f[5]))
    })
}

/// Where a user's system.toml is, from their home.
pub fn user_path(home: &std::path::Path) -> PathBuf {
    home.join(".config/simurvan/system.toml")
}

/// Under `sudo`, the system.toml of the person who ran it: sudo on Arch
/// sets `HOME=/root`, so [`default_path`] would name root's. `None` when
/// there is no `SUDO_USER`, it is root (`sudo -i`), or `passwd` does not
/// know them.
pub fn sudo_user_path(sudo_user: Option<&str>, passwd: &str) -> Option<PathBuf> {
    let user = sudo_user.filter(|u| *u != "root")?;
    home_of(passwd, user).map(|h| user_path(&h))
}

/// The system.toml of the person running this command: the invoking
/// user's under `sudo`, otherwise [`default_path`]. For commands that only
/// read it (`simurvan doctor`); a command that writes it as root would
/// leave a root-owned file in their home.
pub fn caller_path() -> Option<PathBuf> {
    let sudo_user = std::env::var("SUDO_USER").ok();
    // An unreadable /etc/passwd under sudo names no one; then the
    // environment's own location is the only one there is.
    let passwd = match sudo_user {
        Some(_) => passwd_for(sudo_user.as_deref()),
        None => String::new(),
    };
    sudo_user_path(sudo_user.as_deref(), &passwd).or_else(default_path)
}

/// The person a root process reads system.toml for (ADR 0096, audit
/// RX-CL-1): under `sudo`, root (`euid` 0) reads the file `SUDO_USER`
/// owns, so the read goes through [`load_owned`] with that person's uid
/// and never quotes a file the link could point at. `None` when the
/// process is not root, there is no `SUDO_USER`, it is root itself, or
/// `passwd` does not know them: then the caller reads with its own rights.
pub fn sudo_owner(euid: Option<u32>, sudo_user: Option<&str>, passwd: &str) -> Option<u32> {
    let user = sudo_user.filter(|u| *u != "root")?;
    (euid == Some(0)).then(|| uid_of(passwd, user)).flatten()
}

/// [`sudo_owner`] for this process: its effective uid from
/// `/proc/self/status`, `$SUDO_USER` and [`passwd_for`].
pub fn caller_owner() -> Option<u32> {
    let sudo_user = std::env::var("SUDO_USER").ok()?;
    let euid = std::fs::read_to_string("/proc/self/status")
        .ok()
        .and_then(|s| euid_of(&s));
    let passwd = passwd_for(Some(&sudo_user));
    sudo_owner(euid, Some(&sudo_user), &passwd)
}

/// The effective uid in a `/proc/PID/status` text (its `Uid:` line's
/// second field).
fn euid_of(status: &str) -> Option<u32> {
    status
        .lines()
        .find_map(|l| l.strip_prefix("Uid:"))
        .and_then(|v| v.split_whitespace().nth(1))
        .and_then(|v| v.parse().ok())
}

/// Why [`load_for`] has no config to give.
#[derive(Debug, thiserror::Error)]
pub enum NotLoaded {
    /// Read with the caller's own rights: the file's own error.
    #[error(transparent)]
    Config(#[from] ConfigError),
    /// Read for its owner by a more privileged reader: one line that
    /// quotes nothing of the file.
    #[error(transparent)]
    Refused(#[from] Refused),
}

/// Read system.toml for the person running the command: with
/// [`load_owned`] as `owner` when root reads it for them ([`caller_owner`]),
/// otherwise with [`load`]. `Ok(None)` when there is no file.
///
/// # Errors
/// [`NotLoaded::Refused`] for what [`load_owned`] refuses,
/// [`NotLoaded::Config`] for what [`load`] fails on.
pub fn load_for(path: &Path, owner: Option<u32>) -> Result<Option<Loaded>, NotLoaded> {
    match owner {
        Some(uid) => Ok(load_owned(path, uid)?),
        None => match load(path) {
            Ok(l) => Ok(Some(l)),
            Err(ConfigError::Io { source, .. })
                if source.kind() == std::io::ErrorKind::NotFound =>
            {
                Ok(None)
            }
            Err(e) => Err(e.into()),
        },
    }
}

fn default_path_from(xdg: Option<PathBuf>, home: Option<PathBuf>) -> Option<PathBuf> {
    // The XDG spec says relative values must be ignored.
    let base = xdg
        .filter(|p| p.is_absolute())
        .or_else(|| home.filter(|p| p.is_absolute()).map(|h| h.join(".config")))?;
    Some(base.join("simurvan").join("system.toml"))
}

#[cfg(test)]
mod tests {
    /// ADR 0252, Greptile on #301: a system.toml naming its owner's own
    /// theme is valid, found beside the file read, never in the reader's
    /// folder; root reading it for its owner only sees that a regular file
    /// of the owner is there.
    #[test]
    #[allow(clippy::expect_used)]
    fn a_system_toml_may_name_its_owners_own_theme() {
        use std::os::unix::fs::MetadataExt as _;
        let dir = tempfile::tempdir().expect("tmp");
        let themes = dir.path().join("themes");
        std::fs::create_dir(&themes).expect("dir");
        let night = simurvan_theme::BUILTIN
            .iter()
            .find(|(n, _)| *n == "night")
            .map(|(_, s)| s.replace("name = \"night\"", "name = \"mine\""))
            .expect("night");
        std::fs::write(themes.join("mine.toml"), night).expect("write");
        let path = dir.path().join("system.toml");
        let text = "schema_version = 1\n[appearance]\ntheme = \"mine\"\n";
        assert!(load_str(text, &path).is_ok());
        let elsewhere = tempfile::tempdir().expect("tmp");
        assert!(load_str(text, &elsewhere.path().join("system.toml")).is_err());
        std::fs::write(&path, text).expect("write");
        let uid = std::fs::metadata(&path).expect("meta").uid();
        assert!(matches!(load_owned(&path, uid), Ok(Some(_))));
        assert!(load_owned(&path, uid + 1).is_err());
        // ADR 0283: a theme folder counts the same, the file gone.
        let folder_text = std::fs::read_to_string(themes.join("mine.toml")).expect("read");
        std::fs::remove_file(themes.join("mine.toml")).expect("rm");
        assert!(load_str(text, &path).is_err());
        std::fs::create_dir(themes.join("mine")).expect("dir");
        std::fs::write(themes.join("mine/colors.toml"), folder_text).expect("write");
        assert!(load_str(text, &path).is_ok());
        assert!(matches!(load_owned(&path, uid), Ok(Some(_))));
        assert!(load_owned(&path, uid + 1).is_err());
        // ADR 0354 (CodeRabbit on #414): a folder holding only theme.json
        // counts the same for root, which still reads none of it.
        std::fs::remove_file(themes.join("mine/colors.toml")).expect("rm");
        assert!(load_owned(&path, uid).is_err());
        let json = simurvan_theme::generate::from_seed(
            "mine",
            simurvan_theme::Rgb(0xD9, 0xB6, 0x6C),
            None,
            simurvan_theme::Variant::Dark,
        )
        .to_json();
        std::fs::write(themes.join("mine/theme.json"), json).expect("write");
        assert!(load_str(text, &path).is_ok());
        assert!(matches!(load_owned(&path, uid), Ok(Some(_))));
        assert!(load_owned(&path, uid + 1).is_err());
    }

    /// ADR 0231: a system.toml written with a theme's earlier name loads,
    /// as the theme's name now, and validates.
    #[test]
    fn a_themes_earlier_name_loads_as_its_name_now() {
        for (old, new) in simurvan_theme::RENAMED {
            let text = format!("schema_version = 1\n[appearance]\ntheme = \"{old}\"\n");
            let theme = load_str(&text, std::path::Path::new("system.toml"))
                .map(|l| l.config.appearance.theme);
            assert_eq!(theme.ok().as_deref(), Some(new));
        }
    }

    use super::*;

    /// Audit RX-CL-1: root reads for the person `SUDO_USER` names, and
    /// for no one else.
    /// Audit RX-CL-13: a person the name service knows but /etc/passwd
    /// does not (systemd-homed, LDAP, SSSD) had no file under `sudo`.
    #[test]
    fn a_person_only_the_name_service_knows_is_found() {
        let file = "root:x:0:0::/root:/bin/bash\n".to_owned();
        let homed = |u: &str| {
            (u == "saman").then(|| "saman:x:60001:60001::/home/saman:/bin/bash\n".to_owned())
        };
        let passwd = with_account(file.clone(), Some("saman"), homed);
        assert_eq!(
            sudo_user_path(Some("saman"), &passwd),
            Some(PathBuf::from("/home/saman/.config/simurvan/system.toml"))
        );
        assert_eq!(sudo_owner(Some(0), Some("saman"), &passwd), Some(60001));
        // Listed in the file, or root, or unknown: the file as it is.
        assert_eq!(with_account(file.clone(), Some("root"), homed), file);
        assert_eq!(with_account(file.clone(), Some("nobody-here"), homed), file);
        assert_eq!(with_account(file.clone(), None, homed), file);
        // A line for someone else is not taken.
        assert_eq!(
            with_account(file.clone(), Some("ali"), |_| Some(
                "eve:x:7:7::/home/eve:/bin/sh".into()
            )),
            file
        );
    }

    #[test]
    fn sudo_owner_is_the_person_root_reads_for() {
        let passwd = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000::/home/saman:/bin/bash\n";
        assert_eq!(sudo_owner(Some(0), Some("saman"), passwd), Some(1000));
        assert_eq!(sudo_owner(Some(1000), Some("saman"), passwd), None);
        assert_eq!(sudo_owner(None, Some("saman"), passwd), None);
        assert_eq!(sudo_owner(Some(0), Some("root"), passwd), None);
        assert_eq!(sudo_owner(Some(0), Some("ghost"), passwd), None);
        assert_eq!(sudo_owner(Some(0), None, passwd), None);
        assert_eq!(euid_of("Name:\tx\nUid:\t1000\t0\t0\t0\n"), Some(0));
        assert_eq!(euid_of("Name:\tx\n"), None);
    }

    /// Audit RX-CL-1: [`load_for`] reads as the owner when there is one
    /// (a refusal quotes nothing), and with the caller's rights otherwise.
    #[test]
    #[allow(clippy::expect_used)]
    fn load_for_reads_as_the_owner_when_there_is_one() {
        use std::os::unix::fs::MetadataExt as _;
        let t = tempfile::tempdir().expect("tmp");
        let me = std::fs::metadata(t.path()).expect("meta").uid();
        let bad = t.path().join("bad.toml");
        std::fs::write(&bad, "schema_version = 1\nroot:$6$SECRET\n").expect("write");
        let refused = load_for(&bad, Some(me));
        assert!(matches!(refused, Err(NotLoaded::Refused(_))), "{refused:?}");
        assert!(!format!("{refused:?}").contains("SECRET"), "{refused:?}");
        assert!(matches!(
            load_for(&bad, None),
            Err(NotLoaded::Config(ConfigError::Parse { .. }))
        ));
        let none = t.path().join("none.toml");
        assert!(load_for(&none, Some(me)).expect("ok").is_none());
        assert!(load_for(&none, None).expect("ok").is_none());
        let good = t.path().join("good.toml");
        std::fs::write(&good, EXAMPLE).expect("write");
        assert!(load_for(&good, Some(me)).expect("ok").is_some());
        assert!(load_for(&good, None).expect("ok").is_some());
    }

    /// ADR 0096 (audit RC-1): what a privileged reader refuses, and that
    /// a refusal never quotes the file.
    #[test]
    #[allow(clippy::expect_used)]
    fn load_owned_reads_only_a_small_regular_file_of_its_owner() {
        use std::os::unix::fs::MetadataExt as _;
        let t = tempfile::tempdir().expect("tmp");
        let me = std::fs::metadata(t.path()).expect("meta").uid();
        let good = t.path().join("good.toml");
        std::fs::write(&good, EXAMPLE).expect("write");
        assert!(load_owned(&good, me).expect("ok").is_some());
        assert!(
            load_owned(&t.path().join("none.toml"), me)
                .expect("ok")
                .is_none()
        );
        let why = |p: &Path, uid: u32| match load_owned(p, uid) {
            Err(Refused { why, .. }) => why,
            other => format!("not refused: {other:?}"),
        };
        assert!(why(&good, me + 1).contains("belongs to uid"));
        let link = t.path().join("link.toml");
        std::os::unix::fs::symlink(&good, &link).expect("link");
        // Its owner's link to its owner's file is followed (ADR 0149); read
        // for another account, the link is not that account's.
        assert!(load_owned(&link, me).expect("own link").is_some());
        assert_eq!(
            why(&link, me + 1),
            format!("it is a symbolic link not made by uid {}", me + 1)
        );
        // Another account's file: root's /etc/passwd, or (run as root) a
        // file of its own handed to nobody.
        let other = if me == 0 {
            let f = t.path().join("nobodys");
            std::fs::write(&f, EXAMPLE).expect("w");
            std::os::unix::fs::chown(&f, Some(65534), Some(65534)).expect("chown");
            f
        } else {
            PathBuf::from("/etc/passwd")
        };
        let foreign = t.path().join("passwd.toml");
        std::os::unix::fs::symlink(&other, &foreign).expect("link");
        assert_eq!(
            why(&foreign, me),
            format!("it is a symbolic link to no regular file of uid {me}")
        );
        let dangling = t.path().join("dangling.toml");
        std::os::unix::fs::symlink(t.path().join("none"), &dangling).expect("link");
        assert_eq!(
            why(&dangling, me),
            format!("it is a symbolic link to no regular file of uid {me}")
        );
        let to_fifo = t.path().join("to-fifo.toml");
        std::os::unix::fs::symlink(t.path().join("fifo.toml"), &to_fifo).expect("link");
        let fifo = t.path().join("fifo.toml");
        assert!(
            std::process::Command::new("mkfifo")
                .arg(&fifo)
                .status()
                .is_ok_and(|s| s.success())
        );
        assert_eq!(why(&fifo, me), "it is not a regular file");
        assert_eq!(
            why(&to_fifo, me),
            format!("it is a symbolic link to no regular file of uid {me}")
        );
        let big = t.path().join("big.toml");
        std::fs::write(&big, format!("{EXAMPLE}# {}\n", "x".repeat(300 * 1024))).expect("w");
        assert!(why(&big, me).starts_with("it is larger than"));
        let bin = t.path().join("bin.toml");
        std::fs::write(&bin, [0xff, 0xfe, b'\n']).expect("w");
        assert_eq!(why(&bin, me), "it is not UTF-8 text");
        let bad = t.path().join("bad.toml");
        std::fs::write(&bad, "schema_version = 1\nroot:$6$SECRET:1:\n").expect("w");
        let w = why(&bad, me);
        assert_eq!(w, "line 2 is not valid system.toml");
        let e = load_owned(&bad, me).expect_err("refused").to_string();
        assert!(!e.contains("SECRET"), "{e}");
        let typo = t.path().join("typo.toml");
        std::fs::write(&typo, EXAMPLE.replace("\"sunset\"", "\"shafaghh\"")).expect("w");
        let w = why(&typo, me);
        assert!(w.ends_with("not valid") && !w.contains("shafaghh"), "{w}");
    }

    #[test]
    fn finds_a_users_uid() {
        let p = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000::/home/saman:/bin/bash\nbad:x\n";
        assert_eq!(uid_of(p, "saman"), Some(1000));
        assert_eq!(uid_of(p, "root"), Some(0));
        assert_eq!(uid_of(p, "bad"), None);
        assert_eq!(uid_of(p, "ghost"), None);
    }

    #[test]
    fn under_sudo_the_invoking_users_config_is_named() {
        let p = "root:x:0:0::/root:/bin/bash\nsaman:x:1000:1000::/home/saman:/bin/bash\n";
        assert_eq!(
            sudo_user_path(Some("saman"), p),
            Some(PathBuf::from("/home/saman/.config/simurvan/system.toml"))
        );
        // `sudo -i` and a plain root shell are root's own.
        assert_eq!(sudo_user_path(Some("root"), p), None);
        assert_eq!(sudo_user_path(None, p), None);
        assert_eq!(sudo_user_path(Some("ghost"), p), None);
    }

    #[test]
    fn expands_only_a_leading_tilde() {
        use std::path::Path;
        let h = Some(Path::new("/home/s"));
        assert_eq!(
            expand_home(Path::new("~/code/x"), h),
            Path::new("/home/s/code/x")
        );
        assert_eq!(expand_home(Path::new("/srv/x"), h), Path::new("/srv/x"));
        assert_eq!(expand_home(Path::new("~other/x"), h), Path::new("~other/x"));
        assert_eq!(expand_home(Path::new("~/x"), None), Path::new("~/x"));
        assert_eq!(
            expand_home(Path::new("~/x"), Some(Path::new("rel"))),
            Path::new("~/x")
        );
    }

    #[test]
    fn xdg_wins_over_home() {
        let p = default_path_from(Some("/x".into()), Some("/home/u".into()));
        assert_eq!(p, Some(PathBuf::from("/x/simurvan/system.toml")));
    }

    #[test]
    fn relative_xdg_is_ignored() {
        let p = default_path_from(Some("rel".into()), Some("/home/u".into()));
        assert_eq!(
            p,
            Some(PathBuf::from("/home/u/.config/simurvan/system.toml"))
        );
    }

    #[test]
    fn no_base_gives_none() {
        assert_eq!(default_path_from(None, Some("rel".into())), None);
    }
}
