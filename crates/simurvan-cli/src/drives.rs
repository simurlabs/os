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
//! - `{"cancel":N}`: that question is gone (its drive was pulled out);
//!   `{"cancel":0}`: every question is gone (`UDisks2` left the bus);
//! - `{"failed":{"device","label","why"}}`: a mount or an unlock refused
//!   (a wrong passphrase among them, which asks again).
//!
//! Lines in, on stdin: `<id> unlock <passphrase>` to unlock, `<id> no` to
//! leave it locked; the word before the passphrase keeps a passphrase that
//! is the word `no` a passphrase. A passphrase is never on a command line, never in a log, and
//! never kept after the call that uses it.
//!
//! The decision is [`decide`], pure: what a block is, from its properties,
//! decides what is done, and nothing else does.

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::process::ExitCode;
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
    /// `IdUUID`: the filesystem's or the encrypted container's own id,
    /// which a stick pulled out and another put in its place does not
    /// share (empty when it has none).
    pub uuid: String,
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
    /// What the card calls it: the drive's vendor and model (ADR 0318);
    /// empty when `UDisks2` names no drive.
    pub name: String,
    /// The drive's size in bytes, else the block's; 0 when unknown.
    pub size: u64,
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
/// not one of the machine's own disks (nor, for a block with no encrypted
/// drive behind it, is the block itself); then a filesystem not mounted is
/// mounted, and an encrypted container still locked asks for its
/// passphrase. Everything else is left as it is.
pub fn decide(block: &Block, hints: &Block) -> Action {
    // A cleartext device has no drive of its own, so UDisks2 calls it a
    // system block; its encrypted drive's hints are the ones that count.
    let own_system = block.system && block.backing.is_none();
    if !hints.auto || hints.ignore || hints.system || own_system {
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

/// Whether the block read `now` at a path is still the drive `then` was
/// read as (review on #373): the same device, label and id. A path is
/// reused when a stick is pulled out and another plugged into the same
/// port, before the removal is seen here; a passphrase or a mount meant for
/// the first must never reach the second. Nothing read now is never it.
pub fn same_drive(then: &Block, now: Option<&Block>) -> bool {
    now.is_some_and(|n| n.device == then.device && n.uuid == then.uuid && n.label == then.label)
}

/// `UDisks2`'s name has a new owner (`new`), or its first: who counts from
/// now on. A change from an owner the watcher had to another forgets every
/// question and mark, as its leaving does (review on #373: an owner
/// replaced at once sends no leaving), and says so: true when the shell is
/// to be told `{"cancel":0}`.
fn new_owner(owner: &mut Option<String>, new: Option<String>, qs: &mut Questions) -> bool {
    let reset = owner.is_some() && *owner != new;
    if reset {
        qs.reset();
    }
    *owner = new;
    reset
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
    let uuid = b
        .get("IdUUID")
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
        uuid,
        auto: get_bool(b, "HintAuto"),
        ignore: get_bool(b, "HintIgnore"),
        system: get_bool(b, "HintSystem"),
        filesystem: fs.is_some(),
        mounted,
        encrypted: crypt.is_some(),
        unlocked: crypt.and_then(|c| get_path(c, "CleartextDevice")).is_some(),
        backing: get_path(b, "CryptoBackingDevice"),
        name: String::new(),
        size: b
            .get("Size")
            .and_then(|v| u64::try_from(v.try_clone().ok()?).ok())
            .unwrap_or(0),
    })
}

/// A drive's name from its vendor and model as `UDisks2` gives them
/// (padded with spaces, often): both, one, or none.
pub fn drive_name(vendor: &str, model: &str) -> String {
    let words: Vec<&str> = vendor
        .split_whitespace()
        .chain(model.split_whitespace())
        .collect();
    words.join(" ")
}

const I_DRIVE: &str = "org.freedesktop.UDisks2.Drive";

/// `block` named and sized by its drive in `all`, when it has one.
fn with_drive(
    mut block: Block,
    ifaces: &HashMap<String, HashMap<String, OwnedValue>>,
    all: &HashMap<String, HashMap<String, HashMap<String, OwnedValue>>>,
) -> Block {
    let drive = ifaces
        .get(I_BLOCK)
        .and_then(|b| get_path(b, "Drive"))
        .and_then(|d| all.get(&d))
        .and_then(|d| d.get(I_DRIVE));
    if let Some(d) = drive {
        let text = |k: &str| {
            d.get(k)
                .and_then(|v| String::try_from(v.try_clone().ok()?).ok())
                .unwrap_or_default()
        };
        block.name = drive_name(&text("Vendor"), &text("Model"));
        let size = d
            .get("Size")
            .and_then(|v| u64::try_from(v.try_clone().ok()?).ok())
            .unwrap_or(0);
        if size > 0 {
            block.size = size;
        }
    }
    block
}

/// A line of stdin: `<id> unlock <passphrase>` or `<id> no`. The passphrase is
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
    let pass = rest.strip_prefix("unlock ")?;
    (!pass.is_empty()).then(|| Answer::Unlock(id, pass.to_owned()))
}

/// The questions asked and the drives opened here. One thread holds it
/// ([`run`]'s worker), so everything that changes it happens in one order.
#[derive(Debug, Default)]
struct Questions {
    next: u64,
    open: HashMap<u64, (String, Block)>,
    /// Blocks opened here, until they are pulled out or `UDisks2` leaves:
    /// a signal about the drive that arrives after its Unlock asks nothing.
    opened: std::collections::HashSet<String>,
}

impl Questions {
    /// Asks once per block: a block already asked about is not asked again
    /// until answered, nor once opened here.
    fn ask(&mut self, path: &str, block: &Block) -> Option<u64> {
        if self.opened.contains(path) || self.open.values().any(|(p, _)| p == path) {
            return None;
        }
        self.next += 1;
        self.open
            .insert(self.next, (path.to_owned(), block.clone()));
        Some(self.next)
    }

    /// The question `id`, answered: taken away.
    fn take(&mut self, id: u64) -> Option<(String, Block)> {
        self.open.remove(&id)
    }

    fn opened(&mut self, path: &str) {
        self.opened.insert(path.to_owned());
    }

    /// `UDisks2` left the bus: every question, every mark goes (a drive
    /// can be pulled out and another put in its place while it is away,
    /// with nobody to say so). Ids keep counting up, so an old answer
    /// never matches a new question. Its new owner is looked at whole.
    fn reset(&mut self) {
        self.open.clear();
        self.opened.clear();
    }

    /// The questions about the block at `path`, taken away: its drive was
    /// pulled out. Their ids, for the shell.
    fn forget(&mut self, path: &str) -> Vec<u64> {
        let mut ids: Vec<u64> = self
            .open
            .iter()
            .filter(|(_, (p, _))| p == path)
            .map(|(id, _)| *id)
            .collect();
        ids.sort_unstable();
        for id in &ids {
            self.open.remove(id);
        }
        self.opened.remove(path);
        ids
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
    let all: HashMap<String, HashMap<String, HashMap<String, OwnedValue>>> = all
        .iter()
        .map(|(p, i)| (p.as_str().to_owned(), props_of(i)))
        .collect();
    let ifaces = all.get(path)?;
    block_of(ifaces).map(|b| with_drive(b, ifaces, &all))
}

/// The block whose hints count for `block` at `path`.
fn hints_of(conn: &zbus::blocking::Connection, block: &Block) -> Option<Block> {
    match &block.backing {
        Some(b) => read_block(conn, b),
        None => Some(block.clone()),
    }
}

const CAN_OBTAIN: &str = "org.freedesktop.UDisks2.Error.NotAuthorizedCanObtain";

/// A call to `UDisks2`, tried again while it says the person could be
/// allowed (`NotAuthorizedCanObtain`): it announces an unlocked cleartext
/// device before it records who unlocked it, and refuses that person
/// until then, and nothing says when the record is written. 25 tries,
/// 200 ms apart; any other answer is the answer.
///
/// Before each try after the first, `still` says whether the object at the
/// path is still the drive the call was meant for (review on #373):
/// when it is not, no more tries, and the refusal stands.
fn with_retry<T>(
    mut call: impl FnMut() -> zbus::Result<T>,
    mut still: impl FnMut() -> bool,
) -> zbus::Result<T> {
    let mut last = zbus::Error::Failure("not allowed".into());
    for i in 0..25 {
        if i > 0 && !still() {
            break;
        }
        match call() {
            Err(zbus::Error::MethodError(name, m, info)) if name.as_str() == CAN_OBTAIN => {
                last = zbus::Error::MethodError(name, m, info);
                std::thread::sleep(Duration::from_millis(200));
            }
            other => return other,
        }
    }
    Err(last)
}

fn mount(conn: &zbus::blocking::Connection, path: &str, block: &Block) {
    let Ok(p) = zbus::blocking::Proxy::new(conn, DEST, path.to_owned(), I_FS) else {
        return;
    };
    let mut opts: HashMap<&str, zbus::zvariant::Value<'_>> = HashMap::new();
    opts.insert("auth.no_user_interaction", true.into());
    let still = || same_drive(block, read_block(conn, path).as_ref());
    match with_retry(|| p.call::<_, _, String>("Mount", &(opts.clone(),)), still) {
        Ok(at) => {
            out(&json!({"mounted": {"device": block.device, "label": block.label, "path": at}}));
        }
        Err(zbus::Error::MethodError(name, _, _))
            if name.as_str() == "org.freedesktop.UDisks2.Error.AlreadyMounted" => {}
        Err(e) => {
            out(&json!({"failed": {"device": block.device, "label": block.label, "why": why(&e)}}));
        }
    }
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

/// A block looked at: mounted, asked about, or left. `refused_by`: the
/// drive that just refused a passphrase at this path; the ask says
/// `again` only while that same drive is the one read here (ADR 0318).
fn handle(
    conn: &zbus::blocking::Connection,
    path: &str,
    qs: &mut Questions,
    refused_by: Option<&Block>,
) {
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
            if let Some(id) = qs.ask(path, &block) {
                let again = asks_again(refused_by, &block);
                out(
                    &json!({"ask": "unlock", "id": id, "device": block.device, "label": block.label, "name": block.name, "size": block.size, "again": again}),
                );
            }
        }
        Action::Nothing => {}
    }
}

/// How an Unlock ended.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tried {
    Opened,
    /// The drive refused the passphrase.
    Refused,
    /// Anything else: not allowed, no answer, no drive (review on #377:
    /// only a refusal is said to be the passphrase's fault).
    Failed,
}

/// `UDisks2`'s own word for an Unlock that ran and did not open the
/// container: `Error.Failed` (cryptsetup's "No key available"). Not being
/// allowed (`NotAuthorized…`), a cancel, or a call never answered is not
/// a refusal of the passphrase.
const REFUSED: &str = "org.freedesktop.UDisks2.Error.Failed";

/// Whether an Unlock's error is the passphrase refused ([`REFUSED`]).
fn refused(e: &zbus::Error) -> bool {
    matches!(e, zbus::Error::MethodError(name, _, _) if name.as_str() == REFUSED)
}

/// Whether a new ask follows a refusal by this same drive: the drive that
/// refused is still the one at the path (review on #377: a drive swapped
/// in during the retry is asked as new).
fn asks_again(refused_by: Option<&Block>, now: &Block) -> bool {
    refused_by.is_some_and(|b| same_drive(b, Some(now)))
}

fn unlock(conn: &zbus::blocking::Connection, path: &str, block: &Block, pass: String) -> Tried {
    let Ok(p) = zbus::blocking::Proxy::new(conn, DEST, path.to_owned(), I_CRYPT) else {
        return Tried::Failed;
    };
    let mut opts: HashMap<&str, zbus::zvariant::Value<'_>> = HashMap::new();
    opts.insert("auth.no_user_interaction", true.into());
    let still = || same_drive(block, read_block(conn, path).as_ref());
    let r = with_retry(
        || p.call::<_, _, OwnedObjectPath>("Unlock", &(pass.as_str(), opts.clone())),
        still,
    );
    drop(pass);
    match r {
        // The cleartext device arrives as a new block; its own handling
        // mounts it (its hints are this block's).
        Ok(_) => Tried::Opened,
        Err(e) => {
            out(&json!({"failed": {"device": block.device, "label": block.label, "why": why(&e)}}));
            if refused(&e) {
                Tried::Refused
            } else {
                Tried::Failed
            }
        }
    }
}

/// What the worker does next, in the order it arrived.
enum Work {
    /// An `ObjectManager` signal from `UDisks2`'s root.
    Signal(zbus::Message),
    /// The shell's answer.
    Answer(Answer),
    /// `UDisks2` took the name (a new owner, or the start): look at all.
    /// Its unique name, when known: only its signals count from then on.
    Scan(Option<String>),
    /// `UDisks2` left the bus.
    Gone,
    /// The bus itself closed: the watcher ends, and the shell starts it
    /// again (it waits for the bus to come back).
    Closed,
}

/// `simurvan drives watch`.
pub fn run() -> ExitCode {
    // A call UDisks2 never answers ends after 2 min (an Unlock of a slow
    // key derivation takes seconds), so the watcher never stalls for good.
    let timeout = Duration::from_secs(120);
    let conn = match std::env::var("SIMURVAN_DRIVES_BUS") {
        Ok(a) if !a.is_empty() => zbus::blocking::connection::Builder::address(a.as_str())
            .map(|b| b.method_timeout(timeout))
            .and_then(zbus::blocking::connection::Builder::build),
        _ => zbus::blocking::connection::Builder::system()
            .map(|b| b.method_timeout(timeout))
            .and_then(zbus::blocking::connection::Builder::build),
    };
    let conn = match conn {
        Ok(c) => c,
        Err(e) => {
            eprintln!("error: the system bus: {e}");
            return ExitCode::from(3);
        }
    };
    // UDisks2 leaving the bus and coming back (an update, a crash): nothing
    // it had before it took the name is announced again, so each new owner
    // is looked at whole, as at the start.
    let owners = zbus::blocking::fdo::DBusProxy::new(&conn)
        .and_then(|d| d.receive_name_owner_changed_with_args(&[(0, DEST)]));
    // A drive plugged in and a drive pulled out, in the order the bus
    // gives them, on one stream: a stick pulled out and plugged straight
    // back is forgotten before it is asked about again, never after. A
    // signal only says where to look: what is done is read from UDisks2
    // itself, so a signal sent by anyone else changes nothing but a
    // question's going away. Listen first, then look: a drive plugged in
    // between is never missed.
    let rule = zbus::MatchRule::builder()
        .msg_type(zbus::message::Type::Signal)
        .interface("org.freedesktop.DBus.ObjectManager")
        .and_then(|b| b.path(ROOT))
        .map(zbus::match_rule::Builder::build);
    let events = rule.and_then(|r| zbus::blocking::MessageIterator::for_match_rule(r, &conn, None));
    let (Ok(owners), Ok(events)) = (owners, events) else {
        eprintln!("error: could not listen to UDisks2");
        return ExitCode::from(3);
    };
    // Every source only hands its news to one worker, which alone calls
    // UDisks2: a thread that reads signals never waits on a reply, so a
    // burst of signals cannot stall the reading of that reply, and nothing
    // the worker knows changes under it.
    let (tx, rx) = std::sync::mpsc::channel::<Work>();
    {
        let tx = tx.clone();
        std::thread::spawn(move || {
            for msg in events.flatten() {
                if tx.send(Work::Signal(msg)).is_err() {
                    return;
                }
            }
            let _ = tx.send(Work::Closed);
        });
    }
    // Who holds the name now; signals from anyone else are not looked at.
    // Queued before the owner changes are forwarded (Greptile and
    // CodeRabbit on #373): the stream of changes was opened above, so a
    // change after this read waits in it and comes after this scan, never
    // before it, and a newer owner is never overwritten by this one.
    let now = zbus::blocking::fdo::DBusProxy::new(&conn)
        .and_then(|d| d.get_name_owner(DEST.try_into()?).map_err(Into::into))
        .ok()
        .map(|o| o.to_string());
    let _ = tx.send(Work::Scan(now));
    {
        let tx = tx.clone();
        std::thread::spawn(move || {
            for change in owners {
                let Ok(a) = change.args() else { continue };
                let w = if let Some(o) = a.new_owner().as_ref() {
                    Work::Scan(Some(o.to_string()))
                } else {
                    Work::Gone
                };
                if tx.send(w).is_err() {
                    return;
                }
            }
            let _ = tx.send(Work::Closed);
        });
    }
    {
        let tx = tx.clone();
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                if let Some(a) = parse_answer(&line)
                    && tx.send(Work::Answer(a)).is_err()
                {
                    break;
                }
            }
            // The shell closed our stdin: it is gone.
            std::process::exit(0);
        });
    }
    drop(tx);
    work(&conn, &rx)
}

/// The worker: everything that calls `UDisks2` or changes the questions,
/// in the order it arrived.
fn work(conn: &zbus::blocking::Connection, rx: &std::sync::mpsc::Receiver<Work>) -> ExitCode {
    let mut qs = Questions::default();
    let mut owner: Option<String> = None;
    for w in rx {
        match w {
            // The signals and the owner changes come on two streams, so
            // a departed owner's last signals can reach here after its
            // successor was looked at whole: they are dropped, as is a
            // signal anyone else sends (Greptile on #373).
            Work::Signal(msg) => {
                let h = msg.header();
                if from_owner(
                    h.sender().map(zbus::names::UniqueName::as_str),
                    owner.as_deref(),
                ) {
                    event(conn, &msg, &mut qs);
                }
            }
            Work::Scan(o) => {
                if new_owner(&mut owner, o, &mut qs) {
                    out(&json!({"cancel": 0}));
                }
                scan(conn, &mut qs);
            }
            Work::Gone => {
                owner = None;
                qs.reset();
                out(&json!({"cancel": 0}));
                out(&json!({"waiting": "udisks"}));
            }
            Work::Answer(a) => answer(conn, a, &mut qs),
            Work::Closed => {
                eprintln!("error: the system bus closed");
                return ExitCode::from(3);
            }
        }
    }
    ExitCode::SUCCESS
}

/// Whether a signal from `sender` counts: only when it comes from the
/// owner of `UDisks2`'s name the watcher looked at last.
pub fn from_owner(sender: Option<&str>, owner: Option<&str>) -> bool {
    matches!((sender, owner), (Some(s), Some(o)) if s == o)
}

/// The shell's answer to a question still open: `no` leaves the drive
/// locked; a passphrase is tried, and a refusal asks again (a wrong
/// passphrase is no reason to give up). An answer to a question gone does
/// nothing.
fn answer(conn: &zbus::blocking::Connection, a: Answer, qs: &mut Questions) {
    let (id, pass) = match a {
        Answer::Unlock(id, p) => (id, Some(p)),
        Answer::No(id) => (id, None),
    };
    let Some((path, block)) = qs.take(id) else {
        return;
    };
    let Some(pass) = pass else { return };
    // The drive asked about may be gone, its path another's, before its
    // removal is seen here (CodeRabbit on #373): the passphrase goes to
    // no other drive. The question is gone; what is at the path now is
    // looked at afresh.
    if !same_drive(&block, read_block(conn, &path).as_ref()) {
        drop(pass);
        out(&json!({"cancel": id}));
        qs.forget(&path);
        handle(conn, &path, qs, None);
        return;
    }
    match unlock(conn, &path, &block, pass) {
        Tried::Opened => qs.opened(&path),
        Tried::Refused => handle(conn, &path, qs, Some(&block)),
        Tried::Failed => handle(conn, &path, qs, None),
    }
}

/// One `ObjectManager` signal: a block added is looked at; a block or an
/// encrypted container removed takes its questions away.
fn event(conn: &zbus::blocking::Connection, msg: &zbus::Message, qs: &mut Questions) {
    let h = msg.header();
    match h.member().map(zbus::names::MemberName::as_str) {
        Some("InterfacesAdded") => {
            if let Ok((path, _)) = msg.body().deserialize::<(
                OwnedObjectPath,
                HashMap<String, HashMap<String, OwnedValue>>,
            )>() {
                handle(conn, path.as_str(), qs, None);
            }
        }
        Some("InterfacesRemoved") => {
            let Ok((path, ifaces)) = msg.body().deserialize::<(OwnedObjectPath, Vec<String>)>()
            else {
                return;
            };
            if !ifaces.iter().any(|i| i == I_BLOCK || i == I_CRYPT) {
                return;
            }
            for id in qs.forget(path.as_str()) {
                out(&json!({"cancel": id}));
            }
        }
        _ => {}
    }
}

fn manager(
    conn: &zbus::blocking::Connection,
) -> zbus::Result<zbus::blocking::fdo::ObjectManagerProxy<'static>> {
    zbus::blocking::fdo::ObjectManagerProxy::builder(conn)
        .destination(DEST)?
        .path(ROOT)?
        .build()
}

/// Every block there now, looked at; `ready` once `UDisks2` answers,
/// `waiting` while it does not (it is started on demand; the next owner
/// change looks again).
fn scan(conn: &zbus::blocking::Connection, qs: &mut Questions) {
    let all = manager(conn).and_then(|om| om.get_managed_objects().map_err(Into::into));
    let Ok(all) = all else {
        out(&json!({"waiting": "udisks"}));
        return;
    };
    out(&json!({"ready": true}));
    let mut paths: Vec<String> = all.keys().map(|p| p.as_str().to_owned()).collect();
    paths.sort();
    for p in paths {
        handle(conn, &p, qs, None);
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
        // UDisks2 calls it a system block too: it has no drive of its own
        // (CodeRabbit on #373).
        let clear = Block {
            device: "/dev/dm-1".into(),
            filesystem: true,
            system: true,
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
                    ("IdUUID", v(Value::from("1A2B-3C4D"))),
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
        assert_eq!(
            block_of(&fs),
            Some(Block {
                uuid: "1A2B-3C4D".into(),
                ..usb_fs()
            })
        );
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
    fn a_drive_is_named_by_its_vendor_and_model() {
        assert_eq!(drive_name(" SanDisk", "Ultra  "), "SanDisk Ultra");
        assert_eq!(drive_name("", "Cruzer  Blade"), "Cruzer Blade");
        assert_eq!(drive_name("Kingston ", ""), "Kingston");
        assert_eq!(drive_name("  ", ""), "");
    }

    #[test]
    fn only_the_owner_s_signals_count() {
        // Greptile on #373: a departed owner's queued removal, or a
        // signal anyone sends, cancels nothing.
        assert!(from_owner(Some(":1.42"), Some(":1.42")));
        assert!(
            !from_owner(Some(":1.17"), Some(":1.42")),
            "the owner before"
        );
        assert!(!from_owner(Some(":1.42"), None), "no owner now");
        assert!(!from_owner(None, Some(":1.42")));
    }

    #[test]
    fn answers_are_read_and_a_passphrase_kept_whole() {
        assert_eq!(parse_answer("3 no"), Some(Answer::No(3)));
        assert_eq!(
            parse_answer("3 unlock correct horse  battery\n"),
            Some(Answer::Unlock(3, "correct horse  battery".into()))
        );
        assert_eq!(
            parse_answer("3 unlock  lead space"),
            Some(Answer::Unlock(3, " lead space".into()))
        );
        // A passphrase that is the word no is a passphrase (Greptile on
        // #373): only `<id> no` leaves the drive locked.
        assert_eq!(
            parse_answer("3 unlock no"),
            Some(Answer::Unlock(3, "no".into()))
        );
        assert_eq!(parse_answer("3 no\r\n"), Some(Answer::No(3)));
        for bad in [
            "",
            "3",
            "3 ",
            "x unlock pass",
            "-1 unlock pass",
            " 3 unlock pass",
            "3 pass",
            "3 unlock",
            "3 unlock ",
            "3 No",
        ] {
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

    #[test]
    fn a_drive_opened_here_is_not_asked_about_until_pulled_out() {
        let mut q = Questions::default();
        let b = usb_fs();
        assert_eq!(q.ask("/a", &b), Some(1));
        assert_eq!(q.take(1).map(|(p, _)| p), Some("/a".to_owned()));
        assert_eq!(q.take(1), None, "an answer is tried once");
        q.opened("/a");
        assert_eq!(q.ask("/a", &b), None, "opened: a late signal asks nothing");
        q.forget("/a");
        assert_eq!(
            q.ask("/a", &b),
            Some(2),
            "pulled out and back: asked afresh"
        );
    }

    #[test]
    fn udisks_leaving_forgets_every_question_and_mark() {
        // Greptile and CodeRabbit on #373: opened here, UDisks2 leaves,
        // the stick is swapped for a locked one at the same place while it
        // is away; its new owner asks about it.
        let mut q = Questions::default();
        let b = usb_fs();
        q.ask("/a", &b);
        q.take(1);
        q.opened("/a");
        q.ask("/b", &b);
        q.reset();
        assert!(q.open.is_empty());
        assert_eq!(
            q.ask("/a", &b),
            Some(3),
            "the stick in its place is asked about"
        );
        assert_eq!(
            q.ask("/b", &b),
            Some(4),
            "ids keep counting: an old answer matches nothing"
        );
        assert_eq!(q.take(2), None);
    }

    #[test]
    fn a_new_owner_forgets_the_old_one_s_questions_and_marks() {
        // CodeRabbit on #373: an owner replaced at once sends no leaving;
        // its questions and marks must not outlive it.
        let mut q = Questions::default();
        let b = usb_fs();
        let mut owner = None;
        assert!(
            !new_owner(&mut owner, Some(":1.5".into()), &mut q),
            "the first owner cancels nothing"
        );
        q.ask("/a", &b);
        q.ask("/b", &b);
        q.take(2);
        q.opened("/b");
        assert!(
            !new_owner(&mut owner, Some(":1.5".into()), &mut q),
            "the same owner again cancels nothing"
        );
        assert_eq!(q.open.len(), 1);
        assert!(
            new_owner(&mut owner, Some(":1.9".into()), &mut q),
            "another owner cancels all"
        );
        assert_eq!(owner.as_deref(), Some(":1.9"));
        assert!(q.open.is_empty() && q.opened.is_empty());
        assert_eq!(
            q.ask("/b", &b),
            Some(3),
            "the drive at /b is asked about again"
        );
    }

    #[test]
    fn a_passphrase_or_a_mount_goes_only_to_the_drive_it_was_meant_for() {
        // CodeRabbit on #373: a stick swapped for another at the same path
        // before its removal is seen.
        let a = Block {
            uuid: "aaaa".into(),
            encrypted: true,
            ..usb_fs()
        };
        assert!(same_drive(&a, Some(&a.clone())));
        assert!(!same_drive(&a, None), "gone");
        let other = Block {
            uuid: "bbbb".into(),
            ..a.clone()
        };
        assert!(
            !same_drive(&a, Some(&other)),
            "another stick in the same port"
        );
        let renamed = Block {
            device: "/dev/sdc1".into(),
            ..a.clone()
        };
        assert!(!same_drive(&a, Some(&renamed)));
    }

    fn method_error(name: &str) -> zbus::Error {
        zbus::Error::MethodError(
            zbus::names::OwnedErrorName::try_from(name).expect("name"),
            None,
            zbus::Message::method_call("/", "x")
                .expect("msg")
                .build(&())
                .expect("msg"),
        )
    }

    #[test]
    fn only_udisks2_s_failed_is_a_refused_passphrase() {
        // Review on #377: not being allowed is no wrong passphrase.
        assert!(refused(&method_error(REFUSED)));
        assert!(!refused(&method_error(CAN_OBTAIN)));
        assert!(!refused(&method_error(
            "org.freedesktop.UDisks2.Error.NotAuthorized"
        )));
        assert!(!refused(&method_error(
            "org.freedesktop.UDisks2.Error.Cancelled"
        )));
        assert!(!refused(&method_error("org.freedesktop.DBus.Error.Failed")));
        assert!(!refused(&zbus::Error::InputOutput(
            std::io::Error::other("gone").into()
        )));
    }

    #[test]
    fn again_only_for_the_drive_that_refused() {
        // Review on #377: a drive swapped in during the retry is new.
        let a = Block {
            uuid: "aaaa".into(),
            encrypted: true,
            ..usb_fs()
        };
        let b = Block {
            uuid: "bbbb".into(),
            ..a.clone()
        };
        assert!(asks_again(Some(&a), &a));
        assert!(!asks_again(Some(&a), &b));
        assert!(!asks_again(None, &a));
    }

    #[test]
    fn a_retry_stops_once_the_drive_is_another() {
        // CodeRabbit on #373: the tries after an authorization refusal
        // look again at what the path holds.
        let refused = || {
            Err::<(), _>(zbus::Error::MethodError(
                zbus::names::OwnedErrorName::try_from(CAN_OBTAIN).expect("name"),
                None,
                zbus::Message::method_call("/", "x")
                    .expect("msg")
                    .build(&())
                    .expect("msg"),
            ))
        };
        let mut calls = 0;
        let mut looks = 0;
        let r = with_retry(
            || {
                calls += 1;
                refused()
            },
            || {
                looks += 1;
                looks < 2
            },
        );
        assert!(r.is_err());
        assert_eq!(
            calls, 2,
            "tried, looked (still it), tried, looked (another): stopped"
        );
        let mut n = 0;
        assert!(
            with_retry(
                || {
                    n += 1;
                    if n < 3 { refused() } else { Ok(()) }
                },
                || true
            )
            .is_ok(),
            "the same drive is tried until allowed"
        );
    }

    #[test]
    fn a_drive_pulled_out_takes_its_questions() {
        let mut q = Questions::default();
        let b = usb_fs();
        q.ask("/a", &b);
        q.ask("/b", &b);
        assert_eq!(q.forget("/a"), vec![1]);
        assert_eq!(q.forget("/a"), Vec::<u64>::new());
        // Another stick at the same place is asked about afresh.
        assert_eq!(q.ask("/a", &b), Some(3));
        assert_eq!(q.open.keys().copied().max(), Some(3));
        assert!(
            q.open.contains_key(&2),
            "the drive still there keeps its question"
        );
    }
}
