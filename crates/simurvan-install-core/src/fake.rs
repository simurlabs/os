//! A scripted [`Exec`] for tests: expected calls in order, by prefix.

use simurvan_system::{Error, Exec};
use std::cell::RefCell;

/// Something a call changes on disk, as the real program would.
type Effect = (String, Box<dyn Fn()>);

/// An answer made from the call itself (its whole command line), for a
/// program whose output depends on its arguments or on an earlier call.
type Responder = (String, Box<dyn Fn(&str) -> String>);

/// A scripted call's answer: its output, or the exit status and standard
/// error of a failure.
type Reply = Result<String, (i32, String)>;

#[derive(Default)]
pub struct Script {
    /// Each expected call: its prefix and its answer, the output or the
    /// exit status and standard error of a failure.
    pub calls: RefCell<Vec<(String, Reply)>>,
    pub seen: RefCell<Vec<String>>,
    /// Accept any call not scripted, answering empty output (for long
    /// sequences where only some calls matter).
    pub lenient: bool,
    effects: RefCell<Vec<Effect>>,
    responders: RefCell<Vec<Responder>>,
    /// Each call made with standard input: its command line and the input.
    fed: RefCell<Vec<(String, String)>>,
}

impl std::fmt::Debug for Script {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Script")
            .field("calls", &self.calls)
            .field("seen", &self.seen)
            .field("lenient", &self.lenient)
            .finish_non_exhaustive()
    }
}

impl Script {
    pub fn ok(self, prefix: &str, out: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((prefix.to_owned(), Ok(out.to_owned())));
        self
    }
    pub fn fail(self, prefix: &str, err: &str) -> Self {
        self.fail_with(prefix, 1, err)
    }
    /// A failure with exit status `code`, for callers that read it.
    pub fn fail_with(self, prefix: &str, code: i32, err: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((prefix.to_owned(), Err((code, err.to_owned()))));
        self
    }
    /// Run `then` whenever a call starting with `prefix` is made (once
    /// answered as scripted): the files the real program would change.
    pub fn effect(self, prefix: &str, then: impl Fn() + 'static) -> Self {
        self.effects
            .borrow_mut()
            .push((prefix.to_owned(), Box::new(then)));
        self
    }
    /// Answer every call starting with `prefix` with `answer(command)`,
    /// before any scripted call is looked at (it may change files too).
    pub fn respond(self, prefix: &str, answer: impl Fn(&str) -> String + 'static) -> Self {
        self.responders
            .borrow_mut()
            .push((prefix.to_owned(), Box::new(answer)));
        self
    }
    pub fn lenient(mut self) -> Self {
        self.lenient = true;
        self
    }
    pub fn seen(&self) -> Vec<String> {
        self.seen.borrow().clone()
    }
    /// The calls made with standard input, each with what it was given.
    pub fn fed(&self) -> Vec<(String, String)> {
        self.fed.borrow().clone()
    }
    fn next(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        let cmd = std::iter::once(program)
            .chain(args.iter().copied())
            .collect::<Vec<_>>()
            .join(" ");
        self.seen.borrow_mut().push(cmd.clone());
        for (prefix, then) in self.effects.borrow().iter() {
            if cmd.starts_with(prefix.as_str()) {
                then();
            }
        }
        if let Some((_, answer)) = self
            .responders
            .borrow()
            .iter()
            .find(|(p, _)| cmd.starts_with(p.as_str()))
        {
            return Ok(answer(&cmd));
        }
        let mut calls = self.calls.borrow_mut();
        let pos = if self.lenient {
            calls.iter().position(|(p, _)| cmd.starts_with(p.as_str()))
        } else {
            (!calls.is_empty()).then_some(0)
        };
        let Some(i) = pos else {
            return if self.lenient {
                Ok(String::new())
            } else {
                Err(Error::Invalid(format!("unexpected call: {cmd}")))
            };
        };
        let (want, reply) = calls.remove(i);
        if !cmd.starts_with(want.as_str()) {
            return Err(Error::Invalid(format!("expected `{want}…`, got `{cmd}`")));
        }
        reply.map_err(|(code, stderr)| Error::Failed {
            program: program.to_owned(),
            code: Some(code),
            stderr,
        })
    }
}

impl Exec for Script {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        self.next(program, args)
    }
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        Ok(i32::from(self.next(program, args).is_err()))
    }
    fn output_with_input(
        &self,
        program: &str,
        args: &[&str],
        input: &[u8],
    ) -> Result<String, Error> {
        let cmd = std::iter::once(program)
            .chain(args.iter().copied())
            .collect::<Vec<_>>()
            .join(" ");
        self.fed
            .borrow_mut()
            .push((cmd, String::from_utf8_lossy(input).into_owned()));
        self.next(program, args)
    }
}

/// A virtio keyboard in `root`'s sysfs (`virtio_pci`, `virtio_input`), as
/// the kernel links it.
pub fn virtio_keyboard(root: &std::path::Path) {
    use std::os::unix::fs::symlink;
    let dev = root.join("sys/devices/pci0000:00/0000:00:03.0");
    let virtio = dev.join("virtio1");
    let input = virtio.join("input/input7");
    for (d, bus, module) in [
        (&dev, "pci", Some("virtio-pci")),
        (&virtio, "virtio", Some("virtio_input")),
        (&input, "input", None),
    ] {
        assert!(std::fs::create_dir_all(d).is_ok());
        let b = root.join("sys/bus").join(bus);
        assert!(std::fs::create_dir_all(&b).is_ok());
        assert!(symlink(&b, d.join("subsystem")).is_ok());
        if let Some(name) = module {
            let drv = b.join("drivers").join(name);
            let modp = root.join("sys/module").join(name.replace('-', "_"));
            assert!(std::fs::create_dir_all(&drv).is_ok());
            assert!(std::fs::create_dir_all(&modp).is_ok());
            assert!(symlink(&modp, drv.join("module")).is_ok());
            assert!(symlink(&drv, d.join("driver")).is_ok());
        }
    }
    assert!(std::fs::create_dir_all(input.join("capabilities")).is_ok());
    assert!(
        std::fs::write(
            input.join("capabilities/key"),
            "402000000 3803078f800d001 feffffdfffefffff fffffffffffffffe\n"
        )
        .is_ok()
    );
    assert!(std::fs::create_dir_all(root.join("sys/class/input")).is_ok());
    assert!(symlink(&input, root.join("sys/class/input/input7")).is_ok());
}

/// The text of a recorded machine in `tests/fixtures/hardware/` (empty,
/// after a failed assert, when it is missing).
pub fn fixture(name: &str) -> String {
    let p = std::path::Path::new(env!("CARGO_MANIFEST_DIR"))
        .join("../../tests/fixtures/hardware")
        .join(name);
    let text = std::fs::read_to_string(&p).unwrap_or_default();
    assert!(!text.is_empty(), "{} is missing", p.display());
    text
}

fn pair(s: &str) -> Result<(&str, &str), String> {
    s.split_once(':').ok_or_else(|| format!("not a:b: {s}"))
}

/// A machine from a fixture (`tests/fixtures/hardware/`) laid out under
/// `root` the way the kernel shows it, and what the hardware report reads
/// besides (`Extra`). One fact per line:
///
/// ```text
/// efi | efi secureboot=0|1 | bios
/// efivar <name>
/// mem <KiB>
/// pci <slot> <class> <vendor>:<device> <driver|-> [sub=<vendor>:<device>]
/// bootvga <pci slot>                      the firmware's boot display
/// usb <id> <class>/<sub>/<proto> <vendor>:<product> <driver|->
/// net <iface> <wireless|wired> <pci slot|usb id>
/// hci <name>
/// dmi <field> <value, spaces allowed>     /sys/class/dmi/id/<field>
/// cpu <vendor_id> <family> <model> <flag>...   /proc/cpuinfo
/// battery <name> <percent> <status>       a system battery
/// kernel <a kernel log line>
/// disk <path> passed|failing|silent
/// ```
#[allow(
    clippy::many_single_char_names,
    clippy::too_many_lines,
    reason = "one arm per kind of line, short names for the sysfs files it writes"
)]
pub fn machine(root: &std::path::Path, fixture: &str) -> Result<crate::hardware::Extra, String> {
    use std::fs;
    use std::path::{Path, PathBuf};
    let e = |w: &str, err: std::io::Error| format!("{w}: {err}");
    let mk = |p: &str| -> Result<PathBuf, String> {
        let p = root.join(p);
        fs::create_dir_all(&p).map_err(|x| e("mkdir", x))?;
        Ok(p)
    };
    let put = |p: PathBuf, v: &[u8]| fs::write(&p, v).map_err(|x| e("write", x));
    let link = |dir: &Path, name: &str, to: &str| {
        std::os::unix::fs::symlink(to, dir.join(name)).map_err(|x| e("symlink", x))
    };
    let mut x = crate::hardware::Extra::default();
    for l in fixture.lines().map(str::trim) {
        let f: Vec<&str> = l.split_whitespace().collect();
        match f.as_slice() {
            ["bios"] | [] | ["#", ..] => {}
            ["efi", rest @ ..] => {
                let vars = mk("sys/firmware/efi/efivars")?;
                if let Some(v) = rest.first().and_then(|s| s.strip_prefix("secureboot=")) {
                    let b: u8 = v.parse().map_err(|_| format!("secureboot={v}"))?;
                    put(
                        vars.join("SecureBoot-8be4df61-93ca-11d2-aa0d-00e098032b8c"),
                        &[6, 0, 0, 0, b],
                    )?;
                }
            }
            ["efivar", name] => {
                let vars = mk("sys/firmware/efi/efivars")?;
                put(
                    vars.join(format!("{name}-8be4df61-93ca-11d2-aa0d-00e098032b8c")),
                    &[7, 0, 0, 0],
                )?;
            }
            ["mem", k] => {
                mk("proc")?;
                put(
                    root.join("proc/meminfo"),
                    format!("MemTotal: {k} kB\n").as_bytes(),
                )?;
            }
            ["pci", slot, class, ids, drv, rest @ ..] => {
                let d = mk(&format!("sys/bus/pci/devices/{slot}"))?;
                let (v, p) = pair(ids)?;
                put(d.join("class"), format!("0x{class}00\n").as_bytes())?;
                put(d.join("vendor"), format!("0x{v}\n").as_bytes())?;
                put(d.join("device"), format!("0x{p}\n").as_bytes())?;
                match rest {
                    [] => {}
                    [sub] => {
                        let (sv, sd) = sub
                            .strip_prefix("sub=")
                            .ok_or_else(|| format!("not sub=vendor:device: {sub}"))
                            .and_then(pair)?;
                        put(d.join("subsystem_vendor"), format!("0x{sv}\n").as_bytes())?;
                        put(d.join("subsystem_device"), format!("0x{sd}\n").as_bytes())?;
                    }
                    _ => return Err(format!("pci line with more than sub= after it: {l}")),
                }
                if *drv != "-" {
                    link(&d, "driver", &format!("../../../bus/pci/drivers/{drv}"))?;
                }
            }
            ["bootvga", slot] => {
                let d = mk(&format!("sys/bus/pci/devices/{slot}"))?;
                put(d.join("boot_vga"), b"1\n")?;
            }
            ["usb", id, cls, ids, drv] => {
                let (dev, _) = pair(id)?;
                let p = mk(&format!("sys/bus/usb/devices/{dev}"))?;
                let (v, pr) = pair(ids)?;
                put(p.join("idVendor"), v.as_bytes())?;
                put(p.join("idProduct"), pr.as_bytes())?;
                let i = mk(&format!("sys/bus/usb/devices/{id}"))?;
                let c: Vec<&str> = cls.split('/').collect();
                let [cl, sub, pro] = c.as_slice() else {
                    return Err(format!("not class/sub/proto: {cls}"));
                };
                put(i.join("bInterfaceClass"), cl.as_bytes())?;
                put(i.join("bInterfaceSubClass"), sub.as_bytes())?;
                put(i.join("bInterfaceProtocol"), pro.as_bytes())?;
                if *drv != "-" {
                    link(&i, "driver", &format!("../../../../bus/usb/drivers/{drv}"))?;
                }
            }
            ["net", iface, kind, at] => {
                let n = mk(&format!("sys/class/net/{iface}"))?;
                if *kind == "wireless" {
                    mk(&format!("sys/class/net/{iface}/wireless"))?;
                }
                let base = if at.matches(':').count() == 2 {
                    "pci/devices"
                } else {
                    "usb/devices"
                };
                link(&n, "device", &format!("../../../bus/{base}/{at}"))?;
            }
            ["hci", name] => {
                mk(&format!("sys/class/bluetooth/{name}"))?;
            }
            ["dmi", field, value @ ..] if !value.is_empty() => {
                let d = mk("sys/class/dmi/id")?;
                put(d.join(field), format!("{}\n", value.join(" ")).as_bytes())?;
            }
            ["cpu", vendor, family, model, flags @ ..] => {
                mk("proc")?;
                put(
                    root.join("proc/cpuinfo"),
                    format!(
                        "processor\t: 0\nvendor_id\t: {vendor}\ncpu family\t: {family}\nmodel\t\t: {model}\nflags\t\t: {}\n\nprocessor\t: 1\nvendor_id\t: {vendor}\n",
                        flags.join(" ")
                    )
                    .as_bytes(),
                )?;
            }
            ["battery", name, percent, status] => {
                let b = mk(&format!("sys/class/power_supply/{name}"))?;
                put(b.join("type"), b"Battery\n")?;
                put(b.join("capacity"), format!("{percent}\n").as_bytes())?;
                put(b.join("status"), format!("{status}\n").as_bytes())?;
            }
            ["kernel", ..] => {
                x.kernel_log.push_str(l.trim_start_matches("kernel").trim());
                x.kernel_log.push('\n');
            }
            ["disk", path, state] => {
                let j = match *state {
                    "passed" => r#"{"smart_status":{"passed":true}}"#,
                    "failing" => r#"{"smart_status":{"passed":false}}"#,
                    _ => r#"{"smartctl":{"exit_status":4}}"#,
                };
                x.disks.push(((*path).to_owned(), j.to_owned()));
            }
            _ => return Err(format!("fixture line not understood: {l}")),
        }
    }
    Ok(x)
}

/// A live system's root to check answers against (audit IC-5): the time
/// zones the tests use, compiled zones as far as `check_timezone` looks
/// (`TZif`), and `/etc/passwd` and `/etc/group` with system users, one of
/// them (`geoclue2`) not in `answers::RESERVED`.
#[allow(
    clippy::expect_used,
    reason = "a test fails loudly when its fixture cannot be made"
)]
pub fn live() -> tempfile::TempDir {
    let t = tempfile::tempdir().expect("temp dir");
    let zi = t.path().join("usr/share/zoneinfo");
    for z in ["UTC", "Asia/Tehran", "Europe/Berlin"] {
        let f = zi.join(z);
        std::fs::create_dir_all(f.parent().expect("parent")).expect("zoneinfo");
        std::fs::write(&f, "TZif2").expect("zone");
    }
    std::fs::create_dir_all(t.path().join("etc")).expect("etc");
    std::fs::write(
        t.path().join("etc/passwd"),
        "root:x:0:0::/root:/bin/bash\nfwupd:x:961:961::/var/lib/fwupd:/usr/bin/nologin\ngeoclue2:x:960:960::/var/lib/geoclue:/usr/bin/nologin\n",
    )
    .expect("passwd");
    std::fs::write(t.path().join("etc/group"), "root:x:0:\ngeoclue2:x:960:\n").expect("group");
    t
}
