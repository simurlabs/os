//! Drives plugged in (ADR 0316): `simurvan drives watch`.
//!
//! `UDisks2` already knows every block device, whether it may be mounted
//! without asking (its `HintAuto`, set for removable media and drives on
//! USB or a card reader; never for a machine's own disks), and how to mount
//! it for the person at the seat (polkit lets the active session mount and
//! unlock removable media). What it does not do is mount on its own. This
//! command does: it listens to `UDisks2` on the system bus and mounts each
//! filesystem whose block says it may be, and asks the shell for the
//! passphrase of an encrypted one.
//!
//! Lines out (one JSON object each), for the shell that runs it:
//! - `{"ready":true}` once listening (again after udisksd restarts);
//! - `{"waiting":"udisks"}` while `UDisks2` is not on the bus;
//! - `{"mounted":{"device","label","path"}}`;
//! - `{"ask":"unlock","id":N,"device","label"}`: an encrypted drive waits
//!   for its passphrase;
//! - `{"failed":{"device","label","why"}}`: a mount or an unlock refused
//!   (a wrong passphrase among them, which asks again).
//!
//! Lines in, on stdin: `<id> <passphrase>` to unlock, `<id> no` to leave
//! it locked. A passphrase is never on a command line, never in a log, and
//! never kept after the call that uses it.
//!
//! The decision is [`decide`], pure: what a block is, from its properties,
//! decides what is done, and nothing else does.

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::process::ExitCode;
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Value, json};
use zbus::zvariant::{OwnedObjectPath, OwnedValue};

const DEST: &str = "org.freedesktop.UDisks2";
const ROOT: &str = "/org/freedesktop/UDisks2";
const BLOCKS: &str = "/org/freedesktop/UDisks2/block_devices/";
const I_BLOCK: &str = "org.freedesktop.UDisks2.Block";
const I_FS: &str = "org.freedesktop.UDisks2.Filesystem";
const I_CRYPT: &str = "org.freedesktop.UDisks2.Encrypted";

/// What one block device is, as `UDisks2` says it: only what decides.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
#[allow(
    clippy::struct_excessive_bools,
    reason = "each is one of UDisks2's own yes-or-no properties, read as it says"
)]
pub struct Block {
    /// `/dev/sdb1`.
    pub device: String,
    pub label: String,
    /// `HintAuto`: may be mounted without asking.
    pub auto: bool,
    /// `HintIgnore`: hidden from the person (a recovery partition).
    pub ignore: bool,
    /// `HintSystem`: one of the machine's own disks.
    pub system: bool,
    /// It holds a filesystem `UDisks2` can mount.
    pub filesystem: bool,
    /// Where it is mounted now; empty when it is not.
    pub mounted: bool,
    /// It is an encrypted container (LUKS).
    pub encrypted: bool,
    /// The encrypted container is open (its cleartext device exists).
    pub unlocked: bool,
    /// For a cleartext device: the encrypted block it comes from, whose
    /// hints are the ones that count (the cleartext device has none of its
    /// own).
    pub backing: Option<String>,
}

/// What is done with a block.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Mount,
    AskUnlock,
    Nothing,
}

/// The one decision. A block is acted on only when the block its hints
/// come from (`hints`: itself, or for a cleartext device the encrypted
/// block behind it) may be mounted without asking, is not hidden, and is
/// not one of the machine's own disks; then a filesystem not mounted is
/// mounted, and an encrypted container still locked asks for its
/// passphrase. Everything else is left as it is.
pub fn decide(block: &Block, hints: &Block) -> Action {
    if !hints.auto || hints.ignore || hints.system || block.system {
        return Action::Nothing;
    }
    if block.filesystem {
        return if block.mounted {
            Action::Nothing
        } else {
            Action::Mount
        };
    }
    if block.encrypted && !block.unlocked {
        return Action::AskUnlock;
    }
    Action::Nothing
}

/// `UDisks2` gives a device as bytes ending in a NUL (`ay`).
fn bytes_string(v: &OwnedValue) -> Option<String> {
    let bytes: Vec<u8> = v.try_clone().ok()?.try_into().ok()?;
    let end = bytes.iter().position(|&b| b == 0).unwrap_or(bytes.len());
    String::from_utf8(bytes[..end].to_vec()).ok()
}

fn get_bool(props: &HashMap<String, OwnedValue>, key: &str) -> bool {
    props
        .get(key)
        .and_then(|v| bool::try_from(v).ok())
        .unwrap_or(false)
}

fn get_path(props: &HashMap<String, OwnedValue>, key: &str) -> Option<String> {
    let v = props.get(key)?.try_clone().ok()?;
    let p: OwnedObjectPath = v.try_into().ok()?;
    let s = p.as_str();
    (s != "/").then(|| s.to_owned())
}

/// A block from its interfaces' properties, as `GetManagedObjects` and
/// `InterfacesAdded` give them; `None` when it is no block.
pub fn block_of(ifaces: &HashMap<String, HashMap<String, OwnedValue>>) -> Option<Block> {
    let b = ifaces.get(I_BLOCK)?;
    let device = b.get("Device").and_then(bytes_string)?;
    let label = b
        .get("IdLabel")
        .and_then(|v| String::try_from(v.try_clone().ok()?).ok())
        .unwrap_or_default();
    let fs = ifaces.get(I_FS);
    let mounted = fs
        .and_then(|f| f.get("MountPoints"))
        .and_then(|v| Vec::<Vec<u8>>::try_from(v.try_clone().ok()?).ok())
        .is_some_and(|m| !m.is_empty());
    let crypt = ifaces.get(I_CRYPT);
    Some(Block {
        device,
        label,
        auto: get_bool(b, "HintAuto"),
        ignore: get_bool(b, "HintIgnore"),
        system: get_bool(b, "HintSystem"),
        filesystem: fs.is_some(),
        mounted,
        encrypted: crypt.is_some(),
        unlocked: crypt.and_then(|c| get_path(c, "CleartextDevice")).is_some(),
        backing: get_path(b, "CryptoBackingDevice"),
    })
}

/// A line of stdin: `<id> <passphrase>` or `<id> no`. The passphrase is
/// the rest of the line as it is (spaces are a passphrase's own), less
/// the line's end.
#[derive(Debug, PartialEq, Eq)]
pub enum Answer {
    Unlock(u64, String),
    No(u64),
}

pub fn parse_answer(line: &str) -> Option<Answer> {
    let line = line.strip_suffix('\n').unwrap_or(line);
    let line = line.strip_suffix('\r').unwrap_or(line);
    let (id, rest) = line.split_once(' ')?;
    let id: u64 = id.parse().ok()?;
    if rest == "no" {
        return Some(Answer::No(id));
    }
    (!rest.is_empty()).then(|| Answer::Unlock(id, rest.to_owned()))
}

/// Keeps one encrypted block's question until it is answered.
#[derive(Debug, Default)]
struct Questions {
    next: u64,
    open: HashMap<u64, (String, Block)>,
}

impl Questions {
    /// Asks once per block: a block already asked about is not asked again
    /// until answered.
    fn ask(&mut self, path: &str, block: &Block) -> Option<u64> {
        if self.open.values().any(|(p, _)| p == path) {
            return None;
        }
        self.next += 1;
        self.open
            .insert(self.next, (path.to_owned(), block.clone()));
        Some(self.next)
    }
}

fn out(v: &Value) {
    let mut o = std::io::stdout().lock();
    // The shell reads lines; a closed pipe means it is gone, and so are we.
    if writeln!(o, "{v}").and_then(|()| o.flush()).is_err() {
        std::process::exit(0);
    }
}

fn props_of(
    ifaces: &HashMap<zbus::names::OwnedInterfaceName, HashMap<String, OwnedValue>>,
) -> HashMap<String, HashMap<String, OwnedValue>> {
    ifaces
        .iter()
        .map(|(k, v)| {
            (
                k.as_str().to_owned(),
                v.iter()
                    .filter_map(|(n, val)| Some((n.clone(), val.try_clone().ok()?)))
                    .collect(),
            )
        })
        .collect()
}

/// The block at `path`, read now.
fn read_block(conn: &zbus::blocking::Connection, path: &str) -> Option<Block> {
    let om = zbus::blocking::fdo::ObjectManagerProxy::builder(conn)
        .destination(DEST)
        .ok()?
        .path(ROOT)
        .ok()?
        .build()
        .ok()?;
    let all = om.get_managed_objects().ok()?;
    let (_, ifaces) = all.iter().find(|(p, _)| p.as_str() == path)?;
    block_of(&props_of(ifaces))
}

/// The block whose hints count for `block` at `path`.
fn hints_of(conn: &zbus::blocking::Connection, block: &Block) -> Option<Block> {
    match &block.backing {
        Some(b) => read_block(conn, b),
        None => Some(block.clone()),
    }
}

fn mount(conn: &zbus::blocking::Connection, path: &str, block: &Block) {
    let Ok(p) = zbus::blocking::Proxy::new(conn, DEST, path.to_owned(), I_FS) else {
        return;
    };
    let mut opts: HashMap<&str, zbus::zvariant::Value<'_>> = HashMap::new();
    opts.insert("auth.no_user_interaction", true.into());
    // UDisks2 announces an unlocked cleartext device before it records who
    // unlocked it, and until then refuses that person's mount; nothing
    // says when the record is written, so a refusal that could be granted
    // is tried again for up to 5 s.
    for _ in 0..25 {
        match p.call::<_, _, String>("Mount", &(opts.clone(),)) {
            Ok(at) => {
                out(
                    &json!({"mounted": {"device": block.device, "label": block.label, "path": at}}),
                );
                return;
            }
            Err(zbus::Error::MethodError(name, _, _))
                if name.as_str() == "org.freedesktop.UDisks2.Error.NotAuthorizedCanObtain" =>
            {
                std::thread::sleep(Duration::from_millis(200));
            }
            Err(zbus::Error::MethodError(name, _, _))
                if name.as_str() == "org.freedesktop.UDisks2.Error.AlreadyMounted" =>
            {
                return;
            }
            Err(e) => {
                out(
                    &json!({"failed": {"device": block.device, "label": block.label, "why": why(&e)}}),
                );
                return;
            }
        }
    }
    out(&json!({"failed": {"device": block.device, "label": block.label, "why": "not allowed"}}));
}

/// A refusal in a few words, never the passphrase or a path of ours.
fn why(e: &zbus::Error) -> String {
    match e {
        zbus::Error::MethodError(name, _, _) => name
            .as_str()
            .rsplit('.')
            .next()
            .unwrap_or("refused")
            .to_owned(),
        _ => "no answer".to_owned(),
    }
}

fn handle(conn: &zbus::blocking::Connection, path: &str, qs: &Mutex<Questions>) {
    if !path.starts_with(BLOCKS) {
        return;
    }
    let Some(block) = read_block(conn, path) else {
        return;
    };
    let Some(hints) = hints_of(conn, &block) else {
        return;
    };
    match decide(&block, &hints) {
        Action::Mount => mount(conn, path, &block),
        Action::AskUnlock => {
            let id = qs.lock().ok().and_then(|mut q| q.ask(path, &block));
            if let Some(id) = id {
                out(
                    &json!({"ask": "unlock", "id": id, "device": block.device, "label": block.label}),
                );
            }
        }
        Action::Nothing => {}
    }
}

fn unlock(conn: &zbus::blocking::Connection, path: &str, block: &Block, pass: String) -> bool {
    let Ok(p) = zbus::blocking::Proxy::new(conn, DEST, path.to_owned(), I_CRYPT) else {
        return false;
    };
    let mut opts: HashMap<&str, zbus::zvariant::Value<'_>> = HashMap::new();
    opts.insert("auth.no_user_interaction", true.into());
    let r = p.call::<_, _, OwnedObjectPath>("Unlock", &(pass.as_str(), opts));
    drop(pass);
    match r {
        // The cleartext device arrives as a new block; its own handling
        // mounts it (its hints are this block's).
        Ok(_) => true,
        Err(e) => {
            out(&json!({"failed": {"device": block.device, "label": block.label, "why": why(&e)}}));
            false
        }
    }
}

/// `simurvan drives watch`.
pub fn run() -> ExitCode {
    let qs = Arc::new(Mutex::new(Questions::default()));
    let conn = match std::env::var("SIMURVAN_DRIVES_BUS") {
        Ok(a) if !a.is_empty() => zbus::blocking::connection::Builder::address(a.as_str())
            .and_then(zbus::blocking::connection::Builder::build),
        _ => zbus::blocking::Connection::system(),
    };
    let conn = match conn {
        Ok(c) => c,
        Err(e) => {
            eprintln!("error: the system bus: {e}");
            return ExitCode::from(3);
        }
    };
    // Answers from the shell.
    {
        let conn = conn.clone();
        let qs = Arc::clone(&qs);
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                let Some(a) = parse_answer(&line) else {
                    continue;
                };
                let (id, pass) = match a {
                    Answer::Unlock(id, p) => (id, Some(p)),
                    Answer::No(id) => (id, None),
                };
                let Some((path, block)) = qs.lock().ok().and_then(|mut q| q.open.remove(&id))
                else {
                    continue;
                };
                if let Some(p) = pass
                    && !unlock(&conn, &path, &block, p)
                {
                    // Asked again: a wrong passphrase is no reason to give up.
                    handle(&conn, &path, &qs);
                }
            }
            // The shell closed our stdin: it is gone.
            std::process::exit(0);
        });
    }
    loop {
        let om = zbus::blocking::fdo::ObjectManagerProxy::builder(&conn)
            .destination(DEST)
            .and_then(|b| b.path(ROOT))
            .and_then(zbus::blocking::proxy::Builder::build);
        let Ok(om) = om else {
            std::thread::sleep(Duration::from_secs(2));
            continue;
        };
        // Listen first, then look: a drive plugged in between is never
        // missed.
        let Ok(added) = om.receive_interfaces_added() else {
            out(&json!({"waiting": "udisks"}));
            std::thread::sleep(Duration::from_secs(5));
            continue;
        };
        let Ok(all) = om.get_managed_objects() else {
            out(&json!({"waiting": "udisks"}));
            std::thread::sleep(Duration::from_secs(5));
            continue;
        };
        out(&json!({"ready": true}));
        let mut paths: Vec<String> = all.keys().map(|p| p.as_str().to_owned()).collect();
        paths.sort();
        for p in paths {
            handle(&conn, &p, &qs);
        }
        for sig in added {
            if let Ok(a) = sig.args() {
                handle(&conn, a.object_path.as_str(), &qs);
            }
        }
        // The signal stream ended; wait and listen again.
        out(&json!({"waiting": "udisks"}));
        std::thread::sleep(Duration::from_secs(2));
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        clippy::needless_pass_by_value,
        reason = "a test fails loudly on a value it built itself"
    )]
    use super::*;
    use zbus::zvariant::{ObjectPath, Value};

    fn usb_fs() -> Block {
        Block {
            device: "/dev/sdb1".into(),
            label: "KINGSTON".into(),
            auto: true,
            filesystem: true,
            ..Block::default()
        }
    }

    #[test]
    fn a_removable_filesystem_not_mounted_is_mounted() {
        let b = usb_fs();
        assert_eq!(decide(&b, &b), Action::Mount);
    }

    #[test]
    fn one_already_mounted_is_left() {
        let b = Block {
            mounted: true,
            ..usb_fs()
        };
        assert_eq!(decide(&b, &b), Action::Nothing);
    }

    #[test]
    fn the_machines_own_disks_hidden_ones_and_those_not_auto_are_never_touched() {
        for b in [
            Block {
                auto: false,
                ..usb_fs()
            },
            Block {
                ignore: true,
                ..usb_fs()
            },
            Block {
                system: true,
                ..usb_fs()
            },
        ] {
            assert_eq!(decide(&b, &b), Action::Nothing, "{b:?}");
        }
        // A system disk is never acted on even if its hints came from
        // elsewhere.
        let sys = Block {
            system: true,
            ..usb_fs()
        };
        assert_eq!(decide(&sys, &usb_fs()), Action::Nothing);
    }

    #[test]
    fn a_locked_encrypted_drive_asks_an_open_one_does_not() {
        let enc = Block {
            device: "/dev/sdc1".into(),
            auto: true,
            encrypted: true,
            ..Block::default()
        };
        assert_eq!(decide(&enc, &enc), Action::AskUnlock);
        let open = Block {
            unlocked: true,
            ..enc.clone()
        };
        assert_eq!(decide(&open, &open), Action::Nothing);
        let internal = Block {
            system: true,
            ..enc
        };
        assert_eq!(decide(&internal, &internal), Action::Nothing);
    }

    #[test]
    fn a_cleartext_device_takes_its_hints_from_the_encrypted_drive() {
        // The cleartext device of an unlocked USB drive says HintAuto
        // false; the drive behind it says true.
        let clear = Block {
            device: "/dev/dm-1".into(),
            filesystem: true,
            backing: Some(format!("{BLOCKS}sdc1")),
            ..Block::default()
        };
        let drive = Block {
            auto: true,
            encrypted: true,
            unlocked: true,
            ..Block::default()
        };
        assert_eq!(decide(&clear, &drive), Action::Mount);
        // The cleartext of an internal encrypted disk (the root) never.
        let root = Block {
            system: true,
            encrypted: true,
            unlocked: true,
            ..Block::default()
        };
        assert_eq!(decide(&clear, &root), Action::Nothing);
    }

    fn v(x: Value<'_>) -> OwnedValue {
        x.try_to_owned().expect("an owned value")
    }

    fn ifaces(
        list: Vec<(&str, Vec<(&str, OwnedValue)>)>,
    ) -> HashMap<String, HashMap<String, OwnedValue>> {
        list.into_iter()
            .map(|(i, p)| {
                (
                    i.to_owned(),
                    p.into_iter().map(|(k, x)| (k.to_owned(), x)).collect(),
                )
            })
            .collect()
    }

    #[test]
    fn a_block_is_read_from_udisks_properties() {
        let fs = ifaces(vec![
            (
                I_BLOCK,
                vec![
                    ("Device", v(Value::from(b"/dev/sdb1\0".to_vec()))),
                    ("IdLabel", v(Value::from("KINGSTON"))),
                    ("HintAuto", v(Value::from(true))),
                    ("HintIgnore", v(Value::from(false))),
                    ("HintSystem", v(Value::from(false))),
                    (
                        "CryptoBackingDevice",
                        v(Value::from(ObjectPath::try_from("/").expect("path"))),
                    ),
                ],
            ),
            (
                I_FS,
                vec![("MountPoints", v(Value::from(Vec::<Vec<u8>>::new())))],
            ),
        ]);
        assert_eq!(block_of(&fs), Some(usb_fs()));
        let mounted = ifaces(vec![
            (
                I_BLOCK,
                vec![("Device", v(Value::from(b"/dev/sdb1\0".to_vec())))],
            ),
            (
                I_FS,
                vec![(
                    "MountPoints",
                    v(Value::from(vec![b"/run/media/s/K\0".to_vec()])),
                )],
            ),
        ]);
        assert!(block_of(&mounted).expect("a block").mounted);
        let clear = ifaces(vec![(
            I_BLOCK,
            vec![
                ("Device", v(Value::from(b"/dev/dm-1\0".to_vec()))),
                (
                    "CryptoBackingDevice",
                    v(Value::from(
                        ObjectPath::try_from("/org/freedesktop/UDisks2/block_devices/sdc1")
                            .expect("path"),
                    )),
                ),
            ],
        )]);
        assert_eq!(
            block_of(&clear).expect("a block").backing.as_deref(),
            Some("/org/freedesktop/UDisks2/block_devices/sdc1")
        );
        let locked = ifaces(vec![
            (
                I_BLOCK,
                vec![("Device", v(Value::from(b"/dev/sdc1\0".to_vec())))],
            ),
            (
                I_CRYPT,
                vec![(
                    "CleartextDevice",
                    v(Value::from(ObjectPath::try_from("/").expect("path"))),
                )],
            ),
        ]);
        let l = block_of(&locked).expect("a block");
        assert!(l.encrypted && !l.unlocked && !l.filesystem);
        // No Block interface: a drive, a job, the manager.
        assert_eq!(block_of(&ifaces(vec![(I_FS, vec![])])), None);
    }

    #[test]
    fn answers_are_read_and_a_passphrase_kept_whole() {
        assert_eq!(parse_answer("3 no"), Some(Answer::No(3)));
        assert_eq!(
            parse_answer("3 correct horse  battery\n"),
            Some(Answer::Unlock(3, "correct horse  battery".into()))
        );
        assert_eq!(
            parse_answer("3  lead space"),
            Some(Answer::Unlock(3, " lead space".into()))
        );
        assert_eq!(parse_answer("3 no\r\n"), Some(Answer::No(3)));
        for bad in ["", "3", "3 ", "x pass", "-1 pass", " 3 pass"] {
            assert_eq!(parse_answer(bad), None, "{bad:?}");
        }
    }

    #[test]
    fn a_drive_is_asked_about_once_until_answered() {
        let mut q = Questions::default();
        let b = usb_fs();
        assert_eq!(q.ask("/a", &b), Some(1));
        assert_eq!(q.ask("/a", &b), None);
        assert_eq!(q.ask("/b", &b), Some(2));
        q.open.remove(&1);
        assert_eq!(q.ask("/a", &b), Some(3));
    }
}
