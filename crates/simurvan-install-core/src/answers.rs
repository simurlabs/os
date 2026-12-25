//! What the user chose, checked. The interface fills it question by
//! question; `--answers FILE` fills it from `KEY=VALUE` lines (the format
//! the ISO end-to-end test has used since ADR 0007).

use crate::Error;

/// How Simurvan goes onto the disk (ADR 0023 decision 1).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum Install {
    /// Erase the whole disk.
    #[default]
    Disk,
    /// Two new partitions in the largest free gap; nothing else written.
    Free,
}

/// The user's choices. The password and the passphrase are kept only until
/// they are used.
#[derive(Clone, PartialEq, Eq)]
pub struct Answers {
    pub disk: String,
    pub install: Install,
    /// LUKS2 for Simurvan's partition (ADR 0024 decision 4).
    pub encrypt: bool,
    pub passphrase: String,
    /// The person's own name (GECOS), shown by the login screen.
    pub fullname: String,
    pub username: String,
    pub password: String,
    pub hostname: String,
    pub timezone: String,
    pub keymap: String,
    /// Must repeat `disk` to allow erasing it.
    pub erase: String,
}

impl std::fmt::Debug for Answers {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Answers")
            .field("disk", &self.disk)
            .field("install", &self.install)
            .field("encrypt", &self.encrypt)
            .field("passphrase", &"<hidden>")
            .field("fullname", &self.fullname)
            .field("username", &self.username)
            .field("password", &"<hidden>")
            .field("hostname", &self.hostname)
            .field("timezone", &self.timezone)
            .field("keymap", &self.keymap)
            .finish_non_exhaustive()
    }
}

impl Default for Answers {
    fn default() -> Self {
        Self {
            disk: String::new(),
            install: Install::Disk,
            encrypt: false,
            passphrase: String::new(),
            fullname: String::new(),
            username: String::new(),
            password: String::new(),
            hostname: "simurvan".into(),
            timezone: "UTC".into(),
            keymap: "us".into(),
            erase: String::new(),
        }
    }
}

/// A user name Linux and Simurvan accept: lowercase, starts with a letter
/// or `_`, at most 32 characters, not `root`.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_username(u: &str) -> Result<(), String> {
    let mut c = u.chars();
    let first_ok = c.next().is_some_and(|f| f.is_ascii_lowercase() || f == '_');
    if !first_ok
        || u.len() > 32
        || !u
            .chars()
            .all(|x| x.is_ascii_lowercase() || x.is_ascii_digit() || x == '_' || x == '-')
    {
        return Err("lowercase letters, digits, - and _; starting with a letter; up to 32".into());
    }
    if u == "root" {
        return Err("root is not a user name you can choose".into());
    }
    if RESERVED.contains(&u) || u.starts_with("systemd-") {
        return Err(format!(
            "{u} is a name the system itself uses; choose another"
        ));
    }
    Ok(())
}

/// Users and groups the installed system has before its person is added
/// (Arch's filesystem package, systemd, polkit, greetd, dbus and the rest
/// of the image): `useradd` creates a group named like the user, so either
/// kind taken stops the install at *Create your user*, after the disk was
/// erased. [`check_username_free`] adds whatever the live system's own
/// files hold.
pub const RESERVED: &[&str] = &[
    "adm",
    "alpm",
    "audio",
    "avahi",
    "bin",
    "brlapi",
    "clock",
    "colord",
    "daemon",
    "dbus",
    "disk",
    "empower",
    "floppy",
    "ftp",
    "fwupd",
    "games",
    "geoclue",
    "git",
    "greeter",
    "groups",
    "http",
    // ADR 0320: ddcutil's group for the I2C buses (ADR 0314).
    "i2c",
    "input",
    "kmem",
    "kvm",
    "lock",
    "locked",
    "log",
    "lp",
    "mail",
    "mem",
    "network",
    "nm-openconnect",
    "nobody",
    "nogroup",
    "nvidia-persistenced",
    "optical",
    "passim",
    "pcscd",
    "polkitd",
    "power",
    "proc",
    "render",
    "rfkill",
    "rtkit",
    "saned",
    "scanner",
    "seat",
    "sgx",
    "smmsp",
    "storage",
    "sys",
    "tape",
    "tss",
    "tty",
    "usbmux",
    "users",
    "utmp",
    "uucp",
    "uuidd",
    "video",
    "wheel",
];

/// [`check_username`], and not a user or group in `passwd` or `group` (the
/// text of `/etc/passwd` and `/etc/group`).
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_username_free(u: &str, passwd: &str, group: &str) -> Result<(), String> {
    check_username(u)?;
    let taken = passwd
        .lines()
        .chain(group.lines())
        .any(|l| l.split(':').next() == Some(u));
    if taken {
        return Err(format!(
            "{u} is a name the system itself uses; choose another"
        ));
    }
    Ok(())
}

/// The person's name: any script (Persian included), one line, no `:`
/// (the passwd field separator), up to 100 characters.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_fullname(n: &str) -> Result<(), String> {
    let n = n.trim();
    if n.is_empty() {
        Err("your name, as you want it shown".into())
    } else if n.chars().count() > 100 {
        Err("up to 100 characters".into())
    } else if n.chars().any(|c| c == ':' || c == ',' || c.is_control()) {
        Err("no : , or line breaks".into())
    } else {
        Ok(())
    }
}

/// The computer's model as its firmware names it (DMI), for the host name:
/// Lenovo keeps the name people know in `product_version` (`ThinkPad X1
/// Carbon Gen 9`), others in `product_name`. Empty when unknown or a
/// placeholder ("To Be Filled By O.E.M.", "System Product Name").
pub fn machine_model(root: &std::path::Path) -> String {
    let read = |f: &str| {
        std::fs::read_to_string(root.join("sys/class/dmi/id").join(f))
            .map(|s| s.trim().to_owned())
            .unwrap_or_default()
    };
    let vendor = read("sys_vendor").to_ascii_lowercase();
    let version = read("product_version");
    let name = if vendor.starts_with("lenovo") && !placeholder(&version) {
        version
    } else {
        read("product_name")
    };
    if placeholder(&name) {
        String::new()
    } else {
        name
    }
}

fn placeholder(s: &str) -> bool {
    let l = s.to_ascii_lowercase();
    l.is_empty()
        || [
            "o.e.m",
            "system product name",
            "default string",
            "not applicable",
            "standard pc",
            "type1productconfigid",
            "all series",
            "none",
            "x.x",
            "invalid",
            "undefined",
        ]
        .iter()
        .any(|p| l.contains(p))
}

/// A host name from the user name and the model: `saman-thinkpad-x1-carbon`,
/// `saman-xps-13-9310`; `saman-simurvan` when the model is unknown, and
/// `simurvan` with no user name yet. Always passes [`check_hostname`].
pub fn suggest_hostname(username: &str, model: &str) -> String {
    let words: Vec<String> = model
        .to_ascii_lowercase()
        .split(|c: char| !c.is_ascii_alphanumeric())
        .filter(|w| {
            !w.is_empty()
                && ![
                    "notebook",
                    "laptop",
                    "pc",
                    "computer",
                    "system",
                    "inc",
                    "corporation",
                ]
                .contains(w)
        })
        .take(3)
        .map(str::to_owned)
        .collect();
    let user: String = username
        .chars()
        .filter(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        .collect();
    let tail = if words.is_empty() {
        "simurvan".to_owned()
    } else {
        words.join("-")
    };
    let mut h = if user.is_empty() {
        tail
    } else {
        format!("{user}-{tail}")
    };
    h.truncate(63);
    let h = h.trim_matches('-').to_owned();
    if check_hostname(&h).is_ok() {
        h
    } else {
        "simurvan".into()
    }
}

/// A user name from the person's name: the first word's ASCII letters and
/// digits, lowercase (`Saman Shirdel` gives `saman`); empty when the name
/// has none (a name in Persian script), and the field is then typed.
pub fn suggest_username(fullname: &str) -> String {
    let first = fullname.split_whitespace().next().unwrap_or("");
    let s: String = first
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .map(|c| c.to_ascii_lowercase())
        .collect();
    let s = s
        .trim_start_matches(|c: char| c.is_ascii_digit())
        .to_owned();
    if check_username(&s).is_ok() {
        s
    } else {
        String::new()
    }
}

/// The encryption passphrase: at least 8 characters, one line.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_passphrase(p: &str) -> Result<(), String> {
    if p.chars().count() < 8 {
        Err("at least 8 characters".into())
    } else if p.contains('\n') || p.contains('\r') {
        Err("no line breaks".into())
    } else {
        Ok(())
    }
}

/// A host name: lowercase letters, digits and `-`, 1 to 63, no `-` at
/// either end.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_hostname(h: &str) -> Result<(), String> {
    let ok = !h.is_empty()
        && h.len() <= 63
        && !h.starts_with('-')
        && !h.ends_with('-')
        && h.chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
    if ok {
        Ok(())
    } else {
        Err("lowercase letters, digits and -, up to 63, not starting or ending with -".into())
    }
}

/// A password: not empty, no line break.
///
/// # Errors
///
/// Says what is wrong with it.
pub fn check_password(p: &str) -> Result<(), String> {
    if p.is_empty() {
        Err("the password cannot be empty".into())
    } else if p.contains('\n') || p.contains('\r') {
        Err("the password cannot contain a line break".into())
    } else {
        Ok(())
    }
}

/// A time zone known to this system (`Region/City` under `zoneinfo`): a
/// compiled zone, which starts with `TZif`. The tables beside the zones
/// (`zone.tab`, `tzdata.zi`, `leapseconds`) are files too, but
/// `/etc/localtime` pointing at one leaves glibc on UTC, silently (audit
/// IL-06).
///
/// # Errors
///
/// Says it is unknown.
pub fn check_timezone(zoneinfo: &std::path::Path, tz: &str) -> Result<(), String> {
    use std::io::Read as _;
    let safe = !tz.is_empty() && !tz.contains("..") && !tz.starts_with('/');
    let mut magic = [0_u8; 4];
    let tzif = safe
        && std::fs::File::open(zoneinfo.join(tz))
            .and_then(|mut f| f.read_exact(&mut magic))
            .is_ok()
        && &magic == b"TZif";
    if tzif {
        Ok(())
    } else {
        Err(format!("unknown time zone: {tz}"))
    }
}

/// A console keymap name (letters, digits, `-`, `_`).
///
/// # Errors
///
/// Says it is not a keymap name.
pub fn check_keymap(k: &str) -> Result<(), String> {
    if !k.is_empty()
        && k.len() <= 32
        && k.chars()
            .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
    {
        Ok(())
    } else {
        Err(format!("not a keymap name: {k}"))
    }
}

impl Answers {
    /// Read `KEY=VALUE` lines: `DISK`, `USERNAME`, `PASSWORD`, `HOSTNAME`,
    /// `TIMEZONE`, `KEYMAP`, `ERASE`. Values are taken literally; an unknown
    /// key is an error.
    ///
    /// # Errors
    ///
    /// Fails on an unknown key or a line without `=`.
    pub fn parse(text: &str) -> Result<Self, Error> {
        let mut a = Self::default();
        for (n, line) in text.lines().enumerate() {
            if line.trim().is_empty() || line.trim_start().starts_with('#') {
                continue;
            }
            let (k, v) = line
                .split_once('=')
                .ok_or_else(|| Error::Answer(format!("line {}: not KEY=VALUE", n + 1)))?;
            let v = v.to_owned();
            match k.trim() {
                "DISK" => a.disk = v,
                "INSTALL" => {
                    a.install = match v.as_str() {
                        "disk" => Install::Disk,
                        "free" => Install::Free,
                        _ => {
                            return Err(Error::Answer(format!(
                                "line {}: INSTALL is disk or free",
                                n + 1
                            )));
                        }
                    };
                }
                "ENCRYPT" => {
                    a.encrypt = match v.as_str() {
                        "yes" => true,
                        "no" => false,
                        _ => {
                            return Err(Error::Answer(format!(
                                "line {}: ENCRYPT is yes or no",
                                n + 1
                            )));
                        }
                    };
                }
                "PASSPHRASE" => a.passphrase = v,
                "FULLNAME" => a.fullname = v,
                "USERNAME" => a.username = v,
                "PASSWORD" => a.password = v,
                "HOSTNAME" => a.hostname = v,
                "TIMEZONE" => a.timezone = v,
                "KEYMAP" => a.keymap = v,
                "ERASE" => a.erase = v,
                other => return Err(Error::Answer(format!("unknown key: {other}"))),
            }
        }
        Ok(a)
    }

    /// Every answer checked; the first problem is the error.
    ///
    /// # Errors
    ///
    /// Names the answer that is not acceptable.
    pub fn check(&self, zoneinfo: &std::path::Path) -> Result<(), Error> {
        let field = |name: &str, r: Result<(), String>| {
            r.map_err(|e| Error::Answer(format!("{name}: {e}")))
        };
        if self.disk.is_empty() {
            return Err(Error::Answer("DISK: no disk chosen".into()));
        }
        if !self.fullname.is_empty() {
            field("FULLNAME", check_fullname(&self.fullname))?;
        }
        if self.encrypt {
            field("PASSPHRASE", check_passphrase(&self.passphrase))?;
        }
        field("USERNAME", check_username(&self.username))?;
        field("PASSWORD", check_password(&self.password))?;
        field("HOSTNAME", check_hostname(&self.hostname))?;
        field("TIMEZONE", check_timezone(zoneinfo, &self.timezone))?;
        field("KEYMAP", check_keymap(&self.keymap))?;
        Ok(())
    }

    /// [`Self::check`] against the live system whose root is `live` (`/`
    /// on the ISO): its time zones, and the user name free in its
    /// `/etc/passwd` and `/etc/group` as well as [`RESERVED`], since a
    /// name taken there stops the install at *Create the user*, after the
    /// disk was written (audit IC-5). A file that cannot be read adds
    /// nothing to [`RESERVED`].
    ///
    /// # Errors
    ///
    /// `Error::Answer` naming the first answer that is not acceptable.
    pub fn check_live(&self, live: &std::path::Path) -> Result<(), Error> {
        self.check(&live.join("usr/share/zoneinfo"))?;
        let read = |f: &str| std::fs::read_to_string(live.join(f)).unwrap_or_default();
        check_username_free(&self.username, &read("etc/passwd"), &read("etc/group"))
            .map_err(|e| Error::Answer(format!("USERNAME: {e}")))
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    #[test]
    fn reads_the_answers_file_format() {
        let a = Answers::parse(
            "# test\nDISK=/dev/vda\nUSERNAME=saman\nPASSWORD=p=w d\nHOSTNAME=box\nTIMEZONE=Asia/Tehran\nERASE=/dev/vda\n",
        );
        let a = a.unwrap_or_default();
        assert_eq!(a.disk, "/dev/vda");
        assert_eq!(a.password, "p=w d");
        assert_eq!(a.keymap, "us");
        assert!(format!("{a:?}").contains("<hidden>") && !format!("{a:?}").contains("p=w d"));
        assert!(Answers::parse("NOPE=1").is_err());
        assert!(Answers::parse("DISK").is_err());
    }

    /// Audit IL-06: the tables beside the zones (`zone.tab`,
    /// `tzdata.zi`, `leapseconds`) are regular files too, but
    /// `/etc/localtime` pointing at one leaves glibc on UTC, silently.
    #[test]
    fn a_time_zone_is_a_tzif_file_not_any_file_under_zoneinfo() {
        let t = tempfile::tempdir().expect("temp dir");
        let w = |name: &str, body: &[u8]| {
            let p = t.path().join(name);
            std::fs::create_dir_all(p.parent().expect("parent")).expect("dir");
            std::fs::write(p, body).expect("file");
        };
        w("Asia/Tehran", b"TZif2\0\0\0");
        w("UTC", b"TZif2\0\0\0");
        w(
            "zone.tab",
            b"# tzdb timezone descriptions\nIR\t+3540+05126\tAsia/Tehran\n",
        );
        w(
            "tzdata.zi",
            b"# version 2025b\nZ Asia/Tehran 3:25:44 - LMT 1916\n",
        );
        w(
            "leapseconds",
            b"# Leap seconds\nLeap\t1972\tJun\t30\t23:59:60\t+\tS\n",
        );
        w("empty", b"");
        assert_eq!(check_timezone(t.path(), "Asia/Tehran"), Ok(()));
        assert_eq!(check_timezone(t.path(), "UTC"), Ok(()));
        for bad in ["zone.tab", "tzdata.zi", "leapseconds", "empty", "Asia"] {
            assert!(
                check_timezone(t.path(), bad).is_err_and(|e| e.contains(bad)),
                "{bad} taken as a time zone"
            );
        }
    }

    #[test]
    fn checks_every_answer() {
        let t = tempfile::tempdir().expect("temp dir");
        assert!(std::fs::create_dir_all(t.path().join("Asia")).is_ok());
        assert!(std::fs::write(t.path().join("Asia/Tehran"), "TZif").is_ok());
        let good = Answers {
            disk: "/dev/vda".into(),
            username: "saman".into(),
            password: "x".into(),
            hostname: "box".into(),
            timezone: "Asia/Tehran".into(),
            keymap: "us".into(),
            erase: "/dev/vda".into(),
            ..Answers::default()
        };
        assert!(good.check(t.path()).is_ok());
        for (f, bad) in [
            (
                "USERNAME",
                Answers {
                    username: "Root".into(),
                    ..good.clone()
                },
            ),
            (
                "USERNAME",
                Answers {
                    username: "root".into(),
                    ..good.clone()
                },
            ),
            (
                "PASSWORD",
                Answers {
                    password: String::new(),
                    ..good.clone()
                },
            ),
            (
                "HOSTNAME",
                Answers {
                    hostname: "-x".into(),
                    ..good.clone()
                },
            ),
            (
                "TIMEZONE",
                Answers {
                    timezone: "../../etc/passwd".into(),
                    ..good.clone()
                },
            ),
            (
                "TIMEZONE",
                Answers {
                    timezone: "Mars/Base".into(),
                    ..good.clone()
                },
            ),
            (
                "KEYMAP",
                Answers {
                    keymap: "us;rm".into(),
                    ..good.clone()
                },
            ),
            (
                "DISK",
                Answers {
                    disk: String::new(),
                    ..good.clone()
                },
            ),
        ] {
            assert!(
                matches!(bad.check(t.path()), Err(Error::Answer(e)) if e.starts_with(f)),
                "{f}"
            );
        }
    }

    #[test]
    fn the_new_answers_parse_and_old_files_keep_working() {
        let a = Answers::parse(
            "DISK=/dev/nvme0n1\nINSTALL=free\nENCRYPT=yes\nPASSPHRASE=correct horse\nFULLNAME=سامان شیردل\nUSERNAME=saman\n",
        );
        let a = a.expect("answers parse");
        assert_eq!(a.install, Install::Free);
        assert!(a.encrypt);
        assert_eq!(a.fullname, "سامان شیردل");
        assert!(!format!("{a:?}").contains("horse"));
        let old = Answers::parse("DISK=/dev/vda\nUSERNAME=saman\n").unwrap_or_default();
        assert_eq!(old.install, Install::Disk);
        assert!(!old.encrypt);
        assert!(Answers::parse("INSTALL=half\n").is_err());
        assert!(Answers::parse("ENCRYPT=maybe\n").is_err());
    }

    #[test]
    fn names_passphrases_and_suggested_user_names() {
        assert!(check_fullname("Saman Shirdel").is_ok());
        assert!(check_fullname("سامان").is_ok());
        assert!(check_fullname("  ").is_err());
        assert!(check_fullname("a:b").is_err());
        assert!(check_fullname(&"x".repeat(101)).is_err());
        assert_eq!(suggest_username("Saman Shirdel"), "saman");
        assert_eq!(suggest_username("Zoë-Ann O'Neil"), "zoann");
        assert_eq!(suggest_username("سامان شیردل"), "");
        assert_eq!(suggest_username("2pac"), "pac");
        assert!(check_passphrase("1234567").is_err());
        assert!(check_passphrase("12345678").is_ok());
        assert!(check_passphrase("1234567\n8").is_err());
    }

    #[test]
    fn names_the_system_uses_are_refused() {
        for u in [
            "bin",
            "video",
            "wheel",
            "greeter",
            "systemd-network",
            "polkitd",
            // ADR 0221: the image's fwupd and passim users.
            "fwupd",
            "passim",
            // ADR 0320: ddcutil's i2c group (ADR 0314).
            "i2c",
        ] {
            assert!(check_username(u).is_err(), "{u}");
        }
        for u in ["saman", "binx", "videos", "s"] {
            assert!(check_username(u).is_ok(), "{u}");
        }
        let passwd = "root:x:0:0::/root:/bin/bash\nfwupd:x:960:960::/:/usr/bin/nologin\n";
        let group = "root:x:0:root\nplugdev:x:961:\n";
        assert!(check_username_free("fwupd", passwd, group).is_err());
        assert!(check_username_free("plugdev", passwd, group).is_err());
        assert!(check_username_free("saman", passwd, group).is_ok());
        assert!(check_username_free("bin", "", "").is_err());
    }

    #[test]
    fn the_host_name_is_the_user_and_the_model() {
        assert_eq!(
            suggest_hostname("saman", "ThinkPad X1 Carbon Gen 9"),
            "saman-thinkpad-x1-carbon"
        );
        assert_eq!(
            suggest_hostname("saman", "XPS 13 9310"),
            "saman-xps-13-9310"
        );
        assert_eq!(
            suggest_hostname("saman", "HP EliteBook 840 G8 Notebook PC"),
            "saman-hp-elitebook-840"
        );
        assert_eq!(suggest_hostname("saman", ""), "saman-simurvan");
        assert_eq!(suggest_hostname("", ""), "simurvan");
        let long = "a".repeat(80);
        assert!(check_hostname(&suggest_hostname(&long, "Model")).is_ok());
        let t = tempfile::tempdir().expect("temp dir");
        let d = t.path().join("sys/class/dmi/id");
        assert!(std::fs::create_dir_all(&d).is_ok());
        let w = |f: &str, v: &str| assert!(std::fs::write(d.join(f), v).is_ok());
        w("sys_vendor", "LENOVO\n");
        w("product_name", "20XW0026GE\n");
        w("product_version", "ThinkPad X1 Carbon Gen 9\n");
        assert_eq!(machine_model(t.path()), "ThinkPad X1 Carbon Gen 9");
        w("sys_vendor", "QEMU\n");
        w("product_name", "Standard PC (Q35 + ICH9, 2009)\n");
        assert_eq!(machine_model(t.path()), "");
        w("sys_vendor", "ASUS\n");
        w("product_name", "System Product Name\n");
        assert_eq!(machine_model(t.path()), "");
    }
}
