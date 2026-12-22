//! `simurvan bluetooth agent` against a stand-in `BlueZ` on a private bus
//! (ADR 0264): it registers as the default agent, passes a phone's code to
//! the shell, and answers `BlueZ` with the person's yes, no or silence.
//! Skipped where there is no `dbus-daemon`.
#![allow(clippy::unwrap_used, clippy::expect_used, clippy::panic)]
// The stand-in's methods have the shapes D-Bus gives them.
#![allow(
    clippy::needless_pass_by_value,
    clippy::unused_self,
    clippy::used_underscore_binding
)]

use std::io::{BufRead, BufReader, Write};
use std::process::{Child, ChildStdin, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use zbus::interface;
use zbus::zvariant::OwnedObjectPath;

const DEV: &str = "/org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF";

#[derive(Debug, Default)]
struct Seen {
    agent: Option<(String, String, String)>, // sender, path, capability
    default: bool,
    trusted: bool,
}

#[derive(Debug)]
struct Manager(Arc<Mutex<Seen>>);

#[interface(name = "org.bluez.AgentManager1")]
impl Manager {
    fn register_agent(
        &self,
        #[zbus(header)] h: zbus::message::Header<'_>,
        agent: OwnedObjectPath,
        capability: String,
    ) {
        let sender = h.sender().map(ToString::to_string).unwrap_or_default();
        self.0.lock().unwrap().agent = Some((sender, agent.to_string(), capability));
    }
    fn request_default_agent(&self, _agent: OwnedObjectPath) {
        self.0.lock().unwrap().default = true;
    }
    fn unregister_agent(&self, _agent: OwnedObjectPath) {}
}

#[derive(Debug)]
struct Phone(Arc<Mutex<Seen>>);

#[interface(name = "org.bluez.Device1")]
impl Phone {
    #[zbus(property)]
    fn alias(&self) -> String {
        "Saman's Phone".into()
    }
    #[zbus(property)]
    fn address(&self) -> String {
        "AA:BB:CC:DD:EE:FF".into()
    }
    #[zbus(property)]
    fn paired(&self) -> bool {
        false
    }
    #[zbus(property)]
    fn trusted(&self) -> bool {
        self.0.lock().unwrap().trusted
    }
    #[zbus(property)]
    fn set_trusted(&mut self, v: bool) {
        self.0.lock().unwrap().trusted = v;
    }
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

struct Agent {
    child: Child,
    stdin: ChildStdin,
    lines: std::sync::mpsc::Receiver<serde_json::Value>,
}
impl Drop for Agent {
    fn drop(&mut self) {
        let _ = self.child.kill();
    }
}
impl Agent {
    fn next(&self) -> serde_json::Value {
        self.lines
            .recv_timeout(Duration::from_secs(10))
            .expect("a line from the agent")
    }
    fn say(&mut self, s: &str) {
        writeln!(self.stdin, "{s}").unwrap();
    }
}

fn agent(addr: &str, ask_secs: &str) -> Agent {
    let mut child = Command::new(env!("CARGO_BIN_EXE_simurvan"))
        .args(["bluetooth", "agent"])
        .env("SIMURVAN_BT_BUS", addr)
        .env("SIMURVAN_BT_ASK_SECS", ask_secs)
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
    Agent {
        child,
        stdin,
        lines,
    }
}

fn confirm(
    conn: &zbus::blocking::Connection,
    sender: &str,
) -> std::thread::JoinHandle<zbus::Result<()>> {
    let conn = conn.clone();
    let sender = sender.to_owned();
    std::thread::spawn(move || {
        let p = zbus::blocking::Proxy::new(
            &conn,
            sender,
            "/org/simurvan/bluetooth/agent",
            "org.bluez.Agent1",
        )?;
        p.call::<_, _, ()>(
            "RequestConfirmation",
            &(OwnedObjectPath::try_from(DEV)?, 4_242_u32),
        )
    })
}

#[test]
fn the_agent_pairs_a_phone_through_the_person() {
    let Some((_bus, addr)) = bus() else {
        eprintln!("skip: no dbus-daemon");
        return;
    };
    let seen = Arc::new(Mutex::new(Seen::default()));
    let bluez = zbus::blocking::connection::Builder::address(addr.as_str())
        .unwrap()
        .name("org.bluez")
        .unwrap()
        .serve_at("/org/bluez", Manager(Arc::clone(&seen)))
        .unwrap()
        .serve_at(DEV, Phone(Arc::clone(&seen)))
        .unwrap()
        .build()
        .unwrap();

    let mut a = agent(&addr, "2");
    assert_eq!(a.next()["ready"], true, "registered with BlueZ");
    let (sender, path, cap) = seen.lock().unwrap().agent.clone().expect("RegisterAgent");
    assert_eq!(path, "/org/simurvan/bluetooth/agent");
    assert_eq!(cap, "KeyboardDisplay");
    assert!(seen.lock().unwrap().default, "the default agent");

    // The phone shows 004242; the person says it matches.
    let call = confirm(&bluez, &sender);
    let ask = a.next();
    assert_eq!(ask["ask"], "confirm");
    assert_eq!(ask["passkey"], "004242");
    assert_eq!(ask["name"], "Saman's Phone");
    assert_eq!(ask["address"], "AA:BB:CC:DD:EE:FF");
    a.say(&format!("{} yes", ask["id"]));
    assert!(call.join().unwrap().is_ok(), "BlueZ hears yes");
    assert!(
        seen.lock().unwrap().trusted,
        "a device paired here is trusted"
    );

    // The person says no: BlueZ hears Rejected.
    let call = confirm(&bluez, &sender);
    let ask = a.next();
    a.say(&format!("{} no", ask["id"]));
    match call.join().unwrap() {
        Err(zbus::Error::MethodError(n, _, _)) => {
            assert_eq!(n.as_str(), "org.bluez.Error.Rejected");
        }
        other => panic!("expected Rejected, got {other:?}"),
    }

    // Nobody answers: the question goes away and BlueZ hears Canceled.
    let call = confirm(&bluez, &sender);
    let ask = a.next();
    let gone = a.next();
    assert_eq!(gone["cancel"], ask["id"]);
    match call.join().unwrap() {
        Err(zbus::Error::MethodError(n, _, _)) => {
            assert_eq!(n.as_str(), "org.bluez.Error.Canceled");
        }
        other => panic!("expected Canceled, got {other:?}"),
    }
}
