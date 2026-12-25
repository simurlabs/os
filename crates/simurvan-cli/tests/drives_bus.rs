//! `simurvan drives watch` against a stand-in `UDisks2` on a private bus
//! (ADR 0316): a USB stick there before it starts is mounted, the
//! machine's own disk is not, an encrypted stick plugged in later asks for
//! its passphrase, a wrong one asks again, the right one opens it and its
//! cleartext is mounted, and an internal encrypted disk is never asked
//! about. Skipped where there is no `dbus-daemon`.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
// One story, told in the order it happens on the bus.
#![allow(clippy::too_many_lines)]
// The stand-in's methods have the shapes D-Bus gives them.
#![allow(
    clippy::needless_pass_by_value,
    clippy::unused_self,
    clippy::used_underscore_binding
)]

use std::collections::HashMap;
use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use zbus::interface;
use zbus::zvariant::{OwnedObjectPath, OwnedValue};

const ROOT: &str = "/org/freedesktop/UDisks2";
const BLOCKS: &str = "/org/freedesktop/UDisks2/block_devices/";
const PASS: &str = "correct horse  battery";

type Log = Arc<Mutex<Vec<String>>>;

fn none() -> OwnedObjectPath {
    OwnedObjectPath::try_from("/").unwrap()
}

#[derive(Debug, Clone)]
struct Block {
    device: String,
    label: String,
    auto: bool,
    system: bool,
    backing: OwnedObjectPath,
    drive: OwnedObjectPath,
    size: u64,
}

/// A drive, as `UDisks2` says it: who made it and how big it is.
struct Drive {
    vendor: String,
    model: String,
    size: u64,
}

#[interface(name = "org.freedesktop.UDisks2.Drive")]
impl Drive {
    #[zbus(property)]
    fn vendor(&self) -> String {
        self.vendor.clone()
    }
    #[zbus(property)]
    fn model(&self) -> String {
        self.model.clone()
    }
    #[zbus(property)]
    fn size(&self) -> u64 {
        self.size
    }
}

#[interface(name = "org.freedesktop.UDisks2.Block")]
impl Block {
    #[zbus(property)]
    fn device(&self) -> Vec<u8> {
        let mut b = self.device.clone().into_bytes();
        b.push(0);
        b
    }
    #[zbus(property, name = "IdLabel")]
    fn id_label(&self) -> String {
        self.label.clone()
    }
    #[zbus(property, name = "HintAuto")]
    fn hint_auto(&self) -> bool {
        self.auto
    }
    #[zbus(property, name = "HintIgnore")]
    fn hint_ignore(&self) -> bool {
        false
    }
    #[zbus(property, name = "HintSystem")]
    fn hint_system(&self) -> bool {
        self.system
    }
    #[zbus(property, name = "CryptoBackingDevice")]
    fn crypto_backing_device(&self) -> OwnedObjectPath {
        self.backing.clone()
    }
    #[zbus(property)]
    fn drive(&self) -> OwnedObjectPath {
        self.drive.clone()
    }
    #[zbus(property)]
    fn size(&self) -> u64 {
        self.size
    }
}

#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.freedesktop.UDisks2.Error")]
enum UdisksError {
    #[zbus(error)]
    ZBus(zbus::Error),
    AlreadyMounted(String),
    Failed(String),
    NotAuthorized(String),
}

#[derive(Debug)]
struct Fs {
    device: String,
    label: String,
    log: Log,
    mounted: Mutex<bool>,
}

#[interface(name = "org.freedesktop.UDisks2.Filesystem")]
impl Fs {
    #[zbus(property, name = "MountPoints")]
    fn mount_points(&self) -> Vec<Vec<u8>> {
        if *self.mounted.lock().unwrap() {
            vec![format!("/run/media/saman/{}\0", self.label).into_bytes()]
        } else {
            Vec::new()
        }
    }
    fn mount(&self, options: HashMap<String, OwnedValue>) -> Result<String, UdisksError> {
        let mut m = self.mounted.lock().unwrap();
        if *m {
            return Err(UdisksError::AlreadyMounted("mounted".into()));
        }
        *m = true;
        let quiet = options
            .get("auth.no_user_interaction")
            .and_then(|v| bool::try_from(v).ok())
            .unwrap_or(false);
        self.log
            .lock()
            .unwrap()
            .push(format!("mount {} quiet={quiet}", self.device));
        Ok(format!("/run/media/saman/{}", self.label))
    }
}

#[derive(Debug)]
struct Crypt {
    log: Log,
    pass: &'static str,
    clear: &'static str,
    open: Arc<Mutex<bool>>,
}

#[interface(name = "org.freedesktop.UDisks2.Encrypted")]
impl Crypt {
    #[zbus(property, name = "CleartextDevice")]
    fn cleartext_device(&self) -> OwnedObjectPath {
        if *self.open.lock().unwrap() {
            OwnedObjectPath::try_from(format!("{BLOCKS}{}", self.clear.replace('-', "_2d")))
                .unwrap()
        } else {
            none()
        }
    }
    async fn unlock(
        &self,
        #[zbus(object_server)] server: &zbus::ObjectServer,
        #[zbus(header)] hdr: zbus::message::Header<'_>,
        passphrase: String,
        _options: HashMap<String, OwnedValue>,
    ) -> Result<OwnedObjectPath, UdisksError> {
        self.log
            .lock()
            .unwrap()
            .push(format!("unlock {passphrase:?}"));
        // Not allowed, as polkit says it: no word on the passphrase.
        if passphrase == "denied" {
            return Err(UdisksError::NotAuthorized("not allowed".into()));
        }
        // UDisks2's own word for a passphrase that opens nothing.
        if passphrase != self.pass {
            return Err(UdisksError::Failed("No key available".into()));
        }
        let path = format!("{BLOCKS}{}", self.clear.replace('-', "_2d"));
        let backing = h_path(&hdr);
        let block = Block {
            device: format!("/dev/{}", self.clear),
            label: "SECRET".into(),
            // A cleartext device has no hints of its own, and no drive, so
            // UDisks2 calls it a system block.
            auto: false,
            system: true,
            backing: OwnedObjectPath::try_from(backing).unwrap(),
            drive: none(),
            size: 0,
        };
        let fs = Fs {
            device: format!("/dev/{}", self.clear),
            label: "SECRET".into(),
            log: Arc::clone(&self.log),
            mounted: Mutex::new(false),
        };
        // Open, as UDisks2 says it once the cleartext device is there.
        *self.open.lock().unwrap() = true;
        server.at(path.as_str(), block).await?;
        server.at(path.as_str(), fs).await?;
        Ok(OwnedObjectPath::try_from(path).unwrap())
    }
}

fn h_path(h: &zbus::message::Header<'_>) -> String {
    h.path().map(ToString::to_string).unwrap_or_default()
}

struct Bus(Child);
impl Drop for Bus {
    fn drop(&mut self) {
        let _ = self.0.kill();
    }
}

fn bus() -> Option<(Bus, String)> {
    let mut c = Command::new("dbus-daemon")
        .args(["--session", "--nofork", "--print-address"])
        .stdout(Stdio::piped())
        .spawn()
        .ok()?;
    let mut line = String::new();
    BufReader::new(c.stdout.take()?).read_line(&mut line).ok()?;
    Some((Bus(c), line.trim().to_owned()))
}

struct Watch {
    child: Child,
    stdin: ChildStdin,
    lines: std::sync::mpsc::Receiver<serde_json::Value>,
}
impl Drop for Watch {
    fn drop(&mut self) {
        let _ = self.child.kill();
    }
}
impl Watch {
    fn next(&self) -> serde_json::Value {
        self.lines
            .recv_timeout(Duration::from_secs(10))
            .expect("a line from the watcher")
    }
    fn quiet_for(&self, d: Duration) -> Option<serde_json::Value> {
        self.lines.recv_timeout(d).ok()
    }
    /// Whether the watcher ended within `d`, and with what.
    fn ends_within(&mut self, d: Duration) -> Option<std::process::ExitStatus> {
        let until = std::time::Instant::now() + d;
        while std::time::Instant::now() < until {
            if let Ok(Some(st)) = self.child.try_wait() {
                return Some(st);
            }
            std::thread::sleep(Duration::from_millis(50));
        }
        None
    }
    fn say(&mut self, s: &str) {
        writeln!(self.stdin, "{s}").unwrap();
    }
}

fn watch(addr: &str) -> Watch {
    let mut child = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["drives", "watch"])
        .env("SIMURVAN_DRIVES_BUS", addr)
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .spawn()
        .unwrap();
    let stdin = child.stdin.take().unwrap();
    let out = BufReader::new(child.stdout.take().unwrap());
    let (tx, lines) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for l in out.lines().map_while(Result::ok) {
            if let Ok(v) = serde_json::from_str(&l) {
                let _ = tx.send(v);
            }
        }
    });
    Watch {
        child,
        stdin,
        lines,
    }
}

fn plain(device: &str, label: &str, auto: bool, system: bool) -> Block {
    Block {
        device: device.into(),
        label: label.into(),
        auto,
        system,
        backing: none(),
        drive: none(),
        size: 0,
    }
}

#[test]
fn drives_are_mounted_and_unlocked_through_the_person() {
    let Some((daemon, addr)) = bus() else {
        eprintln!("skip: no dbus-daemon");
        return;
    };
    let log: Log = Arc::default();
    let fs = |d: &str, l: &str| Fs {
        device: d.into(),
        label: l.into(),
        log: Arc::clone(&log),
        mounted: Mutex::new(false),
    };
    let udisks = zbus::blocking::connection::Builder::address(addr.as_str())
        .unwrap()
        .name("org.freedesktop.UDisks2")
        .unwrap()
        .serve_at(ROOT, zbus::fdo::ObjectManager)
        .unwrap()
        // The machine's own disk: no HintAuto, HintSystem.
        .serve_at(
            format!("{BLOCKS}nvme0n1p2"),
            plain("/dev/nvme0n1p2", "root", false, true),
        )
        .unwrap()
        .serve_at(format!("{BLOCKS}nvme0n1p2"), fs("/dev/nvme0n1p2", "root"))
        .unwrap()
        // A USB stick, there before the watcher starts.
        .serve_at(
            format!("{BLOCKS}sdb1"),
            plain("/dev/sdb1", "KINGSTON", true, false),
        )
        .unwrap()
        .serve_at(format!("{BLOCKS}sdb1"), fs("/dev/sdb1", "KINGSTON"))
        .unwrap()
        .build()
        .unwrap();

    let mut w = watch(&addr);
    assert_eq!(w.next()["ready"], true, "listening");
    let m = w.next();
    assert_eq!(m["mounted"]["device"], "/dev/sdb1");
    assert_eq!(m["mounted"]["label"], "KINGSTON");
    assert_eq!(m["mounted"]["path"], "/run/media/saman/KINGSTON");
    assert_eq!(
        *log.lock().unwrap(),
        ["mount /dev/sdb1 quiet=true"],
        "the stick mounted without asking, the machine's own disk not"
    );

    // An encrypted stick is plugged in.
    let os = udisks.object_server();
    // Its drive, as UDisks2 names it: vendor and model padded, its size in
    // bytes (a "32 GB" stick).
    let stick = "/org/freedesktop/UDisks2/drives/SanDisk_Ultra_4C53";
    os.at(
        stick,
        Drive {
            vendor: " SanDisk".into(),
            model: "Ultra  ".into(),
            size: 30_752_000_000,
        },
    )
    .unwrap();
    os.at(
        format!("{BLOCKS}sdc1").as_str(),
        Block {
            drive: OwnedObjectPath::try_from(stick).unwrap(),
            size: 30_750_000_000,
            ..plain("/dev/sdc1", "", true, false)
        },
    )
    .unwrap();
    os.at(
        format!("{BLOCKS}sdc1").as_str(),
        Crypt {
            log: Arc::clone(&log),
            pass: PASS,
            clear: "dm-1",
            open: Arc::default(),
        },
    )
    .unwrap();
    let ask = w.next();
    assert_eq!(ask["ask"], "unlock");
    assert_eq!(ask["device"], "/dev/sdc1");
    // What the card says: the drive's own name and the drive's size, and
    // that this is the first ask.
    assert_eq!(ask["name"], "SanDisk Ultra");
    assert_eq!(ask["size"], 30_752_000_000_u64);
    assert_eq!(ask["again"], false);

    // Not allowed (review on #377): asked again, but never as a wrong
    // passphrase.
    w.say(&format!("{} unlock denied", ask["id"]));
    let f = w.next();
    assert_eq!(f["failed"]["why"], "NotAuthorized");
    let ask = w.next();
    assert_eq!(ask["ask"], "unlock");
    assert_eq!(ask["again"], false, "not allowed is no refusal");

    // A wrong passphrase: refused, and asked again.
    w.say(&format!("{} unlock wrong", ask["id"]));
    let f = w.next();
    assert_eq!(f["failed"]["device"], "/dev/sdc1");
    assert!(
        !f.to_string().contains("wrong"),
        "the passphrase is never in a line out: {f}"
    );
    let again = w.next();
    assert_eq!(again["ask"], "unlock");
    assert_ne!(again["id"], ask["id"]);
    assert_eq!(again["again"], true, "asked again after a refusal");

    // The right one, spaces and all: opened, and its cleartext mounted.
    w.say(&format!("{} unlock {PASS}", again["id"]));
    let m = w.next();
    assert_eq!(m["mounted"]["device"], "/dev/dm-1");
    assert_eq!(m["mounted"]["path"], "/run/media/saman/SECRET");
    let seen = log.lock().unwrap().clone();
    assert_eq!(
        seen[1..],
        [
            "unlock \"denied\"".to_owned(),
            "unlock \"wrong\"".to_owned(),
            format!("unlock {PASS:?}"),
            "mount /dev/dm-1 quiet=true".to_owned(),
        ]
    );

    // An internal encrypted disk appears: never asked about.
    os.at(
        format!("{BLOCKS}nvme0n1p3").as_str(),
        plain("/dev/nvme0n1p3", "", false, true),
    )
    .unwrap();
    os.at(
        format!("{BLOCKS}nvme0n1p3").as_str(),
        Crypt {
            log: Arc::clone(&log),
            pass: PASS,
            clear: "dm-1",
            open: Arc::default(),
        },
    )
    .unwrap();
    assert_eq!(w.quiet_for(Duration::from_millis(1500)), None);
    assert_eq!(log.lock().unwrap().len(), 5);

    // A stick asking is pulled out: its question goes (review on #373),
    // and plugged in again it is asked about afresh. Its passphrase is the
    // word no, which unlocks it (Greptile on #373).
    let sdd = format!("{BLOCKS}sdd1");
    let plug = |os: &zbus::blocking::ObjectServer| {
        os.at(sdd.as_str(), plain("/dev/sdd1", "", true, false))
            .unwrap();
        os.at(
            sdd.as_str(),
            Crypt {
                log: Arc::clone(&log),
                pass: "no",
                clear: "dm-2",
                open: Arc::default(),
            },
        )
        .unwrap();
    };
    plug(&os);
    let ask = w.next();
    assert_eq!(ask["device"], "/dev/sdd1");
    os.remove::<Crypt, _>(sdd.as_str()).unwrap();
    os.remove::<Block, _>(sdd.as_str()).unwrap();
    assert_eq!(w.next()["cancel"], ask["id"]);
    w.say(&format!("{} unlock no", ask["id"]));
    plug(&os);
    let again = w.next();
    assert_eq!(again["ask"], "unlock");
    assert_ne!(again["id"], ask["id"]);
    assert_eq!(again["again"], false, "plugged in again: a first ask");
    assert_eq!(
        again["name"], "",
        "plugged in again with no drive named: no name"
    );
    assert_eq!(
        log.lock().unwrap().len(),
        5,
        "an answer to a question gone unlocks nothing"
    );
    // Anyone else on the bus saying the stick was pulled out (or an
    // owner gone saying it late) cancels nothing (Greptile on #373).
    let other = zbus::blocking::connection::Builder::address(addr.as_str())
        .unwrap()
        .build()
        .unwrap();
    other
        .emit_signal(
            None::<()>,
            ROOT,
            "org.freedesktop.DBus.ObjectManager",
            "InterfacesRemoved",
            &(
                OwnedObjectPath::try_from(sdd.as_str()).unwrap(),
                vec!["org.freedesktop.UDisks2.Block"],
            ),
        )
        .unwrap();
    assert_eq!(w.quiet_for(Duration::from_millis(800)), None);
    w.say(&format!("{} unlock no", again["id"]));
    let m = w.next();
    assert_eq!(m["mounted"]["device"], "/dev/dm-2", "{m}");
    assert_eq!(
        log.lock().unwrap()[5..],
        ["unlock \"no\"", "mount /dev/dm-2 quiet=true"]
    );

    // UDisks2 leaves the bus and comes back with a stick already there
    // (CodeRabbit on #373): the watcher says it waits, then looks whole.
    drop(os);
    drop(udisks);
    assert_eq!(w.next()["cancel"], 0);
    assert_eq!(w.next()["waiting"], "udisks");
    let _again = zbus::blocking::connection::Builder::address(addr.as_str())
        .unwrap()
        .serve_at(ROOT, zbus::fdo::ObjectManager)
        .unwrap()
        .serve_at(
            format!("{BLOCKS}sde1"),
            plain("/dev/sde1", "SANDISK", true, false),
        )
        .unwrap()
        .serve_at(format!("{BLOCKS}sde1"), fs("/dev/sde1", "SANDISK"))
        .unwrap()
        .name("org.freedesktop.UDisks2")
        .unwrap()
        .build()
        .unwrap();
    // Its own announcement of the stick and the watcher's look at it all
    // may come in either order: ready, and the stick mounted once.
    let lines = [w.next(), w.next()];
    assert!(lines.iter().any(|l| l["ready"] == true), "{lines:?}");
    assert!(
        lines.iter().any(|l| l["mounted"]["device"] == "/dev/sde1"),
        "{lines:?}"
    );
    assert_eq!(w.quiet_for(Duration::from_millis(800)), None);
    assert_eq!(
        log.lock()
            .unwrap()
            .iter()
            .filter(|l| l.starts_with("mount /dev/sde1"))
            .count(),
        1
    );

    // The bus itself closes (Greptile on #373): the watcher ends, so the
    // shell starts it again, rather than waiting on nothing.
    drop(daemon);
    let st = w
        .ends_within(Duration::from_secs(5))
        .expect("the watcher ends");
    assert!(!st.success(), "ends with an error: {st:?}");
}
