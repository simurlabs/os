//! The Bluetooth pairing agent (ADR 0264): `simurvan bluetooth agent`.
//!
//! `BlueZ` pairs only through an agent: a phone shows a six-digit code and
//! waits for this computer to say the same code is on its screen; a
//! keyboard wants a code typed on it; an old device wants a PIN. With no
//! agent `BlueZ` refuses every pairing that needs one of these, which is
//! every phone. The shell starts this command and keeps it running; it
//! registers itself as the default agent and passes each question to the
//! shell as one JSON line on stdout, and the shell's answer comes back on
//! stdin as `<id> yes [value]` or `<id> no`.
//!
//! Lines out (one JSON object each):
//! - `{"ready":true}` once registered, again after bluetoothd restarts;
//! - `{"waiting":"bluez"}` while `BlueZ` is not on the bus;
//! - `{"ask":"confirm"|"authorize"|"service"|"pin"|"passkey","id":N,
//!   "name":..,"address":..,"path":..,["passkey":"012345"],["uuid":..]}`;
//! - `{"show":"passkey"|"pin","name":..,"address":..,"path":..,
//!   "passkey"|"pin":..,["entered":N]}`: a code to type on the device;
//! - `{"cancel":N}` (or `{"cancel":0}` for every question): `BlueZ` or the
//!   time ran out; the shell takes the question away.

use std::collections::HashMap;
use std::io::{BufRead, Write};
use std::process::ExitCode;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use serde_json::{Map, Value, json};
use zbus::interface;
use zbus::zvariant::{ObjectPath, OwnedObjectPath};

/// Where the agent lives on the bus.
pub const AGENT_PATH: &str = "/org/simurvan/bluetooth/agent";
/// It can show a code and take one typed: every pairing method `BlueZ` has.
pub const CAPABILITY: &str = "KeyboardDisplay";
/// How long a question waits for the person (a phone gives up near 30 s).
const ASK_SECS: u64 = 60;

/// The person's answer to one question.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Answer {
    Yes(Option<String>),
    No,
}

/// `<id> yes [value]` or `<id> no`; anything else is no answer.
pub fn parse_reply(line: &str) -> Option<(u64, Answer)> {
    let mut it = line.trim().splitn(3, ' ');
    let id = it.next()?.parse().ok()?;
    match it.next()? {
        "yes" => Some((id, Answer::Yes(it.next().map(str::to_owned)))),
        "no" => Some((id, Answer::No)),
        _ => None,
    }
}

/// A passkey as the device shows it: always six digits.
pub fn passkey_text(passkey: u32) -> String {
    format!("{passkey:06}")
}

/// A typed passkey: one to six digits.
pub fn passkey_value(text: &str) -> Option<u32> {
    let t = text.trim();
    if t.is_empty() || t.len() > 6 || !t.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    t.parse().ok()
}

/// A typed PIN: 1 to 16 printable characters (the Bluetooth limit).
pub fn pin_value(text: &str) -> Option<String> {
    let t = text.trim();
    (!t.is_empty() && t.len() <= 16 && t.bytes().all(|b| b.is_ascii_graphic()))
        .then(|| t.to_owned())
}

/// `BlueZ`'s own errors, as a device and bluetoothd expect them.
#[derive(Debug, zbus::DBusError)]
#[zbus(prefix = "org.bluez.Error")]
pub enum BluezError {
    #[zbus(error)]
    ZBus(zbus::Error),
    Rejected(String),
    Canceled(String),
}

/// What the agent shares with the thread reading stdin.
struct Shared {
    out: Mutex<Box<dyn Write + Send>>,
    pending: Mutex<HashMap<u64, async_channel::Sender<Answer>>>,
    next: AtomicU64,
}

impl Shared {
    fn emit(&self, v: &Value) {
        if let Ok(mut o) = self.out.lock() {
            let _ = writeln!(o, "{v}");
            let _ = o.flush();
        }
    }
    fn answer(&self, id: u64, a: Answer) {
        let tx = self.pending.lock().ok().and_then(|mut p| p.remove(&id));
        if let Some(tx) = tx {
            let _ = tx.try_send(a);
        }
    }
    /// `BlueZ` cancelled: every open question ends unanswered.
    fn cancel_all(&self) {
        let all: Vec<_> = self
            .pending
            .lock()
            .map(|mut p| p.drain().collect())
            .unwrap_or_default();
        for (_, tx) in all {
            tx.close();
        }
        self.emit(&json!({ "cancel": 0 }));
    }
}

/// A device as the person knows it.
struct Device {
    path: String,
    name: String,
    address: String,
    paired: bool,
}

async fn device(conn: &zbus::Connection, path: &ObjectPath<'_>) -> Device {
    let mut d = Device {
        path: path.to_string(),
        name: String::new(),
        address: String::new(),
        paired: false,
    };
    if let Ok(p) = zbus::Proxy::new(conn, "org.bluez", path.to_owned(), "org.bluez.Device1").await {
        d.name = p.get_property::<String>("Alias").await.unwrap_or_default();
        d.address = p
            .get_property::<String>("Address")
            .await
            .unwrap_or_default();
        d.paired = p.get_property::<bool>("Paired").await.unwrap_or(false);
    }
    if d.name.is_empty() {
        d.name.clone_from(&d.address);
    }
    d
}

/// Trusted: it reconnects later without asking again (the person said yes).
async fn trust(conn: &zbus::Connection, path: &ObjectPath<'_>) {
    if let Ok(p) = zbus::Proxy::new(conn, "org.bluez", path.to_owned(), "org.bluez.Device1").await {
        let _ = p.set_property("Trusted", true).await;
    }
}

/// The agent `BlueZ` calls.
pub struct Agent {
    shared: Arc<Shared>,
    ask_for: Duration,
}

impl std::fmt::Debug for Agent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Agent").finish_non_exhaustive()
    }
}

impl Agent {
    fn base(d: &Device) -> Map<String, Value> {
        let mut m = Map::new();
        m.insert("name".into(), json!(d.name));
        m.insert("address".into(), json!(d.address));
        m.insert("path".into(), json!(d.path));
        m
    }

    /// Ask the person; wait for the answer, `BlueZ`'s cancel or the time.
    async fn ask(
        &self,
        kind: &str,
        d: &Device,
        extra: &[(&str, Value)],
    ) -> Result<Option<String>, BluezError> {
        let id = self.shared.next.fetch_add(1, Ordering::SeqCst);
        let (tx, rx) = async_channel::bounded(1);
        if let Ok(mut p) = self.shared.pending.lock() {
            p.insert(id, tx);
        }
        let mut m = Self::base(d);
        m.insert("ask".into(), json!(kind));
        m.insert("id".into(), json!(id));
        for (k, v) in extra {
            m.insert((*k).into(), v.clone());
        }
        self.shared.emit(&Value::Object(m));
        let wait = self.ask_for;
        let got = futures_lite::future::or(async { rx.recv().await.ok() }, async {
            async_io::Timer::after(wait).await;
            None
        })
        .await;
        if let Ok(mut p) = self.shared.pending.lock() {
            p.remove(&id);
        }
        match got {
            Some(Answer::Yes(v)) => Ok(v),
            Some(Answer::No) => Err(BluezError::Rejected("Declined on this computer".into())),
            None => {
                self.shared.emit(&json!({ "cancel": id }));
                Err(BluezError::Canceled("No answer on this computer".into()))
            }
        }
    }
}

#[interface(name = "org.bluez.Agent1")]
impl Agent {
    // BlueZ lets go of the agent; nothing to give back.
    #[allow(clippy::unused_self)]
    fn release(&self) {}

    async fn request_pin_code(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
    ) -> Result<String, BluezError> {
        let d = self::device(conn, &device).await;
        let v = self.ask("pin", &d, &[]).await?;
        let pin = v
            .as_deref()
            .and_then(pin_value)
            .ok_or_else(|| BluezError::Rejected("No PIN".into()))?;
        trust(conn, &device).await;
        Ok(pin)
    }

    async fn display_pin_code(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
        pincode: String,
    ) {
        let d = self::device(conn, &device).await;
        let mut m = Self::base(&d);
        m.insert("show".into(), json!("pin"));
        m.insert("pin".into(), json!(pincode));
        self.shared.emit(&Value::Object(m));
    }

    async fn request_passkey(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
    ) -> Result<u32, BluezError> {
        let d = self::device(conn, &device).await;
        let v = self.ask("passkey", &d, &[]).await?;
        let key = v
            .as_deref()
            .and_then(passkey_value)
            .ok_or_else(|| BluezError::Rejected("No passkey".into()))?;
        trust(conn, &device).await;
        Ok(key)
    }

    async fn display_passkey(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
        passkey: u32,
        entered: u16,
    ) {
        let d = self::device(conn, &device).await;
        let mut m = Self::base(&d);
        m.insert("show".into(), json!("passkey"));
        m.insert("passkey".into(), json!(passkey_text(passkey)));
        m.insert("entered".into(), json!(entered));
        self.shared.emit(&Value::Object(m));
    }

    async fn request_confirmation(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
        passkey: u32,
    ) -> Result<(), BluezError> {
        let d = self::device(conn, &device).await;
        self.ask("confirm", &d, &[("passkey", json!(passkey_text(passkey)))])
            .await?;
        trust(conn, &device).await;
        Ok(())
    }

    async fn request_authorization(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
    ) -> Result<(), BluezError> {
        let d = self::device(conn, &device).await;
        self.ask("authorize", &d, &[]).await?;
        trust(conn, &device).await;
        Ok(())
    }

    /// A paired device may use its services; anything else asks first.
    async fn authorize_service(
        &self,
        #[zbus(connection)] conn: &zbus::Connection,
        device: ObjectPath<'_>,
        uuid: String,
    ) -> Result<(), BluezError> {
        let d = self::device(conn, &device).await;
        if d.paired {
            return Ok(());
        }
        self.ask("service", &d, &[("uuid", json!(uuid))])
            .await
            .map(|_| ())
    }

    fn cancel(&self) {
        self.shared.cancel_all();
    }
}

/// Register with `BlueZ` and become the default agent.
fn register(conn: &zbus::blocking::Connection) -> zbus::Result<()> {
    let path = OwnedObjectPath::try_from(AGENT_PATH)?;
    let mgr =
        zbus::blocking::Proxy::new(conn, "org.bluez", "/org/bluez", "org.bluez.AgentManager1")?;
    // Registered already (bluetoothd kept us): fine, become default again.
    if let Err(e) = mgr.call::<_, _, ()>("RegisterAgent", &(&path, CAPABILITY)) {
        let already = matches!(&e, zbus::Error::MethodError(n, _, _) if n.as_str() == "org.bluez.Error.AlreadyExists");
        if !already {
            return Err(e);
        }
    }
    mgr.call::<_, _, ()>("RequestDefaultAgent", &(&path,))
}

/// `simurvan bluetooth agent`: runs until stdin closes (the shell left).
pub fn run() -> ExitCode {
    let ask_for = std::env::var("SIMURVAN_BT_ASK_SECS")
        .ok()
        .and_then(|s| s.parse().ok())
        .map_or(Duration::from_secs(ASK_SECS), Duration::from_secs);
    let shared = Arc::new(Shared {
        out: Mutex::new(Box::new(std::io::stdout())),
        pending: Mutex::new(HashMap::new()),
        next: AtomicU64::new(1),
    });
    let built = (|| -> zbus::Result<zbus::blocking::Connection> {
        let b = match std::env::var("SIMURVAN_BT_BUS") {
            Ok(a) if !a.is_empty() => zbus::blocking::connection::Builder::address(a.as_str())?,
            _ => zbus::blocking::connection::Builder::system()?,
        };
        b.serve_at(
            AGENT_PATH,
            Agent {
                shared: Arc::clone(&shared),
                ask_for,
            },
        )?
        .build()
    })();
    let conn = match built {
        Ok(c) => c,
        Err(e) => {
            eprintln!("simurvan bluetooth agent: no system bus: {e}");
            return ExitCode::from(1);
        }
    };

    // The shell's answers; when it leaves, the agent leaves BlueZ too.
    {
        let shared = Arc::clone(&shared);
        let conn = conn.clone();
        std::thread::spawn(move || {
            for line in std::io::stdin().lock().lines() {
                let Ok(line) = line else { break };
                if let Some((id, a)) = parse_reply(&line) {
                    shared.answer(id, a);
                }
            }
            if let (Ok(p), Ok(path)) = (
                zbus::blocking::Proxy::new(
                    &conn,
                    "org.bluez",
                    "/org/bluez",
                    "org.bluez.AgentManager1",
                ),
                OwnedObjectPath::try_from(AGENT_PATH),
            ) {
                let _ = p.call::<_, _, ()>("UnregisterAgent", &(&path,));
            }
            std::process::exit(0);
        });
    }

    let announce = |conn: &zbus::blocking::Connection| match register(conn) {
        Ok(()) => shared.emit(&json!({ "ready": true })),
        Err(e) => {
            eprintln!("simurvan bluetooth agent: not registered yet: {e}");
            shared.emit(&json!({ "waiting": "bluez" }));
        }
    };
    let watch = (|| -> zbus::Result<_> {
        let dbus = zbus::blocking::fdo::DBusProxy::new(&conn)?;
        dbus.receive_name_owner_changed_with_args(&[(0, "org.bluez")])
    })();
    announce(&conn);
    match watch {
        // bluetoothd started again (an update, `simurvan system
        // bluetooth-restart`): register with the new one.
        Ok(changes) => {
            for change in changes {
                let Ok(args) = change.args() else { continue };
                if args.new_owner().is_some() {
                    announce(&conn);
                } else {
                    shared.cancel_all();
                    shared.emit(&json!({ "waiting": "bluez" }));
                }
            }
        }
        Err(e) => {
            eprintln!("simurvan bluetooth agent: cannot watch for bluetoothd: {e}");
            loop {
                std::thread::park();
            }
        }
    }
    ExitCode::SUCCESS
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replies_are_read() {
        assert_eq!(parse_reply("3 yes"), Some((3, Answer::Yes(None))));
        assert_eq!(
            parse_reply("4 yes 0042\n"),
            Some((4, Answer::Yes(Some("0042".into()))))
        );
        assert_eq!(parse_reply("5 no"), Some((5, Answer::No)));
        assert_eq!(parse_reply("x yes"), None);
        assert_eq!(parse_reply("6 maybe"), None);
        assert_eq!(parse_reply(""), None);
    }

    #[test]
    fn a_passkey_is_six_digits() {
        assert_eq!(passkey_text(42), "000042");
        assert_eq!(passkey_text(123_456), "123456");
    }

    #[test]
    fn typed_codes_are_checked() {
        assert_eq!(passkey_value("012345"), Some(12345));
        assert_eq!(passkey_value("1234567"), None);
        assert_eq!(passkey_value("12a4"), None);
        assert_eq!(passkey_value(""), None);
        assert_eq!(pin_value(" 0000 "), Some("0000".into()));
        assert_eq!(pin_value("12345678901234567"), None);
        assert_eq!(pin_value(""), None);
    }
}
