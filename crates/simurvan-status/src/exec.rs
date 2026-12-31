//! Running helper programs (`nmcli`, `brightnessctl`, …) with a deadline.
//!
//! Every external call goes through [`Runner`], so tests replace the
//! machine with a script of expected calls and canned output.

use crate::Error;
use std::io::{Read, Write};
use std::os::unix::process::CommandExt;
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::Receiver;
use std::time::{Duration, Instant};

/// Runs a program and returns its standard output.
pub trait Runner {
    /// Run `program args…`, feeding `stdin` when given. A non-zero exit is an
    /// error carrying the program's standard error.
    ///
    /// # Errors
    ///
    /// Fails when the program cannot start, exits non-zero, or outlives `timeout`.
    fn run(
        &self,
        program: &str,
        args: &[&str],
        stdin: Option<&[u8]>,
        timeout: Duration,
    ) -> Result<String, Error>;
}

/// Runs real processes.
#[derive(Debug, Default, Clone, Copy)]
pub struct System;

impl Runner for System {
    fn run(
        &self,
        program: &str,
        args: &[&str],
        stdin: Option<&[u8]>,
        timeout: Duration,
    ) -> Result<String, Error> {
        let spawn_error = |source| Error::Spawn {
            program: program.to_owned(),
            source,
        };
        // A group of its own, so a timeout stops whatever the program
        // started too (a process left holding its output open).
        let mut child = Command::new(program)
            .args(args)
            .env("LC_ALL", "C")
            .process_group(0)
            .stdin(if stdin.is_some() {
                Stdio::piped()
            } else {
                Stdio::null()
            })
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(spawn_error)?;
        let deadline = Instant::now() + timeout;

        if let (Some(bytes), Some(mut pipe)) = (stdin, child.stdin.take()) {
            // Dropping the pipe closes it so the program sees end of input.
            if let Err(source) = pipe.write_all(bytes) {
                stop(&mut child);
                return Err(spawn_error(source));
            }
        }

        // Read the pipes on threads so a chatty program cannot block on a
        // full pipe while we wait for it.
        let out = child.stdout.take().map(spawn_reader);
        let err = child.stderr.take().map(spawn_reader);

        let timed_out = || Error::Timeout {
            program: program.to_owned(),
            seconds: timeout.as_secs(),
        };
        let status = loop {
            match child.try_wait() {
                Ok(Some(status)) => break status,
                Ok(None) if Instant::now() >= deadline => {
                    stop(&mut child);
                    return Err(timed_out());
                }
                Ok(None) => std::thread::sleep(Duration::from_millis(20)),
                Err(source) => {
                    stop(&mut child);
                    return Err(spawn_error(source));
                }
            }
        };

        // The program has ended, but something it started can still hold
        // its output open: read until the deadline, then stop the group.
        let Some([stdout, stderr]) = collect(&[out, err], deadline, &child) else {
            return Err(timed_out());
        };
        if status.success() {
            Ok(stdout)
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: status.code(),
                stderr: stderr.trim().to_owned(),
                stdout,
            })
        }
    }
}

/// How long the output may take to end once its writers were stopped.
const GRACE: Duration = Duration::from_secs(1);

/// Stops the program and everything in its group, and reaps it. Best
/// effort: it may have ended in between.
fn stop(child: &mut Child) {
    kill_group(child);
    let _ = child.kill();
    let _ = child.wait();
}

/// `SIGKILL` to the program's process group (its id: `process_group(0)`).
/// The id stays the group's while any process is left in it, even once the
/// program itself is reaped; it is sent only while the program runs or its
/// output is still held open by something it started.
fn kill_group(child: &Child) {
    let _ = rustix::process::kill_process_group(
        rustix::process::Pid::from_child(child),
        rustix::process::Signal::KILL,
    );
}

/// What the readers read, waiting for them until `deadline`. Past it, the
/// program's group is stopped, which ends its output, and the readers get
/// a moment more. `None` when the output still did not end (a process that
/// left the group holds it open).
fn collect(
    readers: &[Option<Receiver<String>>; 2],
    deadline: Instant,
    child: &Child,
) -> Option<[String; 2]> {
    let wait = |r: &Option<Receiver<String>>, d: Duration| match r {
        Some(r) => r.recv_timeout(d).ok(),
        None => Some(String::new()),
    };
    let mut got = readers
        .each_ref()
        .map(|r| wait(r, deadline.saturating_duration_since(Instant::now())));
    if got.iter().any(Option::is_none) {
        kill_group(child);
        for (g, r) in got.iter_mut().zip(readers) {
            if g.is_none() {
                *g = wait(r, GRACE);
            }
        }
    }
    let [Some(out), Some(err)] = got else {
        return None;
    };
    Some([out, err])
}

/// Reads `r` to its end on a thread; the text arrives on the channel.
fn spawn_reader<R: Read + Send + 'static>(mut r: R) -> Receiver<String> {
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = r.read_to_end(&mut buf);
        let _ = tx.send(String::from_utf8_lossy(&buf).into_owned());
    });
    rx
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::{Runner, System};
    use crate::Error;
    use std::path::Path;
    use std::time::{Duration, Instant};

    /// Runs `sh -c script` through [`System`] on a thread and gives up after
    /// `limit`, so a call that never returns fails the test instead of
    /// hanging it.
    fn run_sh(script: &str, timeout: Duration, limit: Duration) -> Option<Result<String, Error>> {
        let script = script.to_owned();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let _ = tx.send(System.run("sh", &["-c", &script], None, timeout));
        });
        rx.recv_timeout(limit).ok()
    }

    /// `pid` from the file a script wrote it to.
    fn pid_in(file: &Path) -> u32 {
        std::fs::read_to_string(file)
            .expect("pid file")
            .trim()
            .parse()
            .expect("pid")
    }

    /// A `/proc/PID/stat` line is the process that started at `start`
    /// (its field 22, in clock ticks since boot) and has not ended (a
    /// zombie has). Another process given the same pid after it ended
    /// started later, so it is not it: on a busy runner a pid is reused
    /// within a second, and a check by pid alone saw the stopped process
    /// "alive" again (Tests, host-1, on b9f4f9fa).
    fn runs_as(stat: &str, start: &str) -> bool {
        stat.rsplit_once(") ").is_some_and(|(_, rest)| {
            let f: Vec<&str> = rest.split_whitespace().collect();
            f.first().is_some_and(|s| *s != "Z") && f.get(19) == Some(&start)
        })
    }

    /// The process `pid` that started at `start` still runs.
    fn alive(pid: u32, start: &str) -> bool {
        std::fs::read_to_string(format!("/proc/{pid}/stat")).is_ok_and(|stat| runs_as(&stat, start))
    }

    #[test]
    fn a_pid_given_to_another_process_is_not_the_one_watched() {
        let run = "9 (sleep) S 1 9 9 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 5000 8192";
        assert!(runs_as(run, "5000"));
        let reused = "9 (bash) S 1 9 9 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 7000 8192";
        assert!(
            !runs_as(reused, "5000"),
            "the same pid, started later: another process"
        );
        let zombie = "9 (sleep) Z 1 9 9 0 -1 0 0 0 0 0 0 0 0 0 20 0 1 0 5000 0";
        assert!(!runs_as(zombie, "5000"), "a zombie has ended");
        assert!(!runs_as("", "5000"));
    }

    /// The pids of this process's children called `comm`, ended or not.
    fn children_named(comm: &str) -> Vec<u32> {
        let me = std::process::id().to_string();
        let mut out = Vec::new();
        for entry in std::fs::read_dir("/proc")
            .expect("/proc")
            .filter_map(Result::ok)
        {
            let Ok(stat) = std::fs::read_to_string(entry.path().join("stat")) else {
                continue;
            };
            let Some((head, rest)) = stat.rsplit_once(") ") else {
                continue;
            };
            let Some((pid, name)) = head.split_once(" (") else {
                continue;
            };
            let parent = rest.split_whitespace().nth(1);
            if name == comm && parent == Some(me.as_str()) {
                out.extend(pid.parse::<u32>().ok());
            }
        }
        out
    }

    /// A helper that leaves a process behind holding its output (a daemon
    /// it started, `sleep &`) used to hold the call until that process
    /// ended: the output was read to its end with no deadline. Audit RC-12.
    #[test]
    fn a_process_left_holding_the_output_does_not_hold_the_call() {
        let t = tempfile::tempdir().expect("temp dir");
        let pid_file = t.path().join("pid");
        let start_file = t.path().join("start");
        let script = format!(
            "sleep 60 & echo $! >'{}'; cut -d' ' -f22 /proc/$!/stat >'{}'; echo hi",
            pid_file.display(),
            start_file.display()
        );
        let started = Instant::now();
        let got = run_sh(&script, Duration::from_secs(1), Duration::from_secs(15));
        assert!(
            got.is_some(),
            "RC-12: the call was still waiting after 15 s for a process holding its output"
        );
        assert!(started.elapsed() < Duration::from_secs(15));
        assert_eq!(got.and_then(Result::ok).as_deref(), Some("hi\n"));
        // The call returns once the output's last reader is gone, which the
        // killed process closes before the kernel makes it a zombie; its
        // end is seen a moment later (audit RX-CL-19).
        // On a loaded runner the end can take seconds to be seen; 30 s is
        // still well under the 60 the process would live unstopped, so a
        // call that never stops it still fails here.
        let pid = pid_in(&pid_file);
        let start = std::fs::read_to_string(&start_file).expect("start file");
        let start = start.trim();
        let deadline = Instant::now() + Duration::from_secs(30);
        while alive(pid, start) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            !alive(pid, start),
            "RC-12: the process left behind was stopped ({})",
            std::fs::read_to_string(format!("/proc/{pid}/stat")).unwrap_or_default()
        );
    }

    /// A timeout stopped the helper but not what it had started, which
    /// kept running (and kept its output open). Audit RC-12.
    #[test]
    fn a_timeout_stops_everything_the_helper_started() {
        let t = tempfile::tempdir().expect("temp dir");
        let pid_file = t.path().join("pid");
        let start_file = t.path().join("start");
        let script = format!(
            "sleep 60 & echo $! >'{}'; cut -d' ' -f22 /proc/$!/stat >'{}'; wait",
            pid_file.display(),
            start_file.display()
        );
        let got = run_sh(&script, Duration::from_secs(1), Duration::from_secs(15));
        assert!(matches!(got, Some(Err(Error::Timeout { .. }))), "{got:?}");
        let pid = pid_in(&pid_file);
        let start = std::fs::read_to_string(&start_file).expect("start file");
        let start = start.trim();
        // SIGKILL is delivered at once, the end is seen a moment later.
        // 30 s, as above: under the 60 an unstopped process lives.
        let deadline = Instant::now() + Duration::from_secs(30);
        while alive(pid, start) && Instant::now() < deadline {
            std::thread::sleep(Duration::from_millis(20));
        }
        assert!(
            !alive(pid, start),
            "RC-12: a timeout stopped the helper's own children too ({})",
            std::fs::read_to_string(format!("/proc/{pid}/stat")).unwrap_or_default()
        );
    }

    /// A helper that ends without reading its input made writing the input
    /// fail, and the call returned without waiting for the helper, which
    /// stayed a zombie. Audit RC-12.
    #[test]
    fn a_helper_that_does_not_read_its_input_is_waited_for() {
        let t = tempfile::tempdir().expect("temp dir");
        // A name of its own, to find exactly this child in /proc.
        let program = t.path().join("rc12-noread");
        std::os::unix::fs::symlink("/bin/true", &program).expect("symlink");
        let program = program.to_string_lossy().into_owned();
        let input = vec![b'x'; 1 << 20];
        let got = System.run(&program, &[], Some(&input), Duration::from_secs(10));
        assert!(got.is_err(), "{got:?}");
        assert_eq!(
            children_named("rc12-noread"),
            Vec::<u32>::new(),
            "RC-12: the helper was left unreaped"
        );
    }
}

#[cfg(test)]
pub(crate) mod fake {
    use super::Runner;
    use crate::Error;
    use std::cell::RefCell;
    use std::time::Duration;

    /// One expected call and what it returns.
    pub struct Call {
        pub cmdline: String,
        pub stdin: Option<String>,
        pub result: Result<String, String>,
    }

    /// Replays calls in order and fails the test on anything unexpected.
    #[derive(Default)]
    pub struct Script {
        pub calls: RefCell<Vec<Call>>,
        pub seen: RefCell<Vec<(String, Option<String>)>>,
    }

    impl std::fmt::Debug for Script {
        fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
            f.write_str("Script")
        }
    }

    impl Script {
        pub fn expect(self, cmdline: &str, out: &str) -> Self {
            self.calls.borrow_mut().push(Call {
                cmdline: cmdline.to_owned(),
                stdin: None,
                result: Ok(out.to_owned()),
            });
            self
        }

        pub fn expect_fail(self, cmdline: &str, stderr: &str) -> Self {
            self.calls.borrow_mut().push(Call {
                cmdline: cmdline.to_owned(),
                stdin: None,
                result: Err(stderr.to_owned()),
            });
            self
        }

        pub fn done(&self) -> bool {
            self.calls.borrow().is_empty()
        }
    }

    impl Runner for Script {
        fn run(
            &self,
            program: &str,
            args: &[&str],
            stdin: Option<&[u8]>,
            _timeout: Duration,
        ) -> Result<String, Error> {
            let cmdline = std::iter::once(program)
                .chain(args.iter().copied())
                .collect::<Vec<_>>()
                .join(" ");
            let stdin = stdin.map(|b| String::from_utf8_lossy(b).into_owned());
            self.seen
                .borrow_mut()
                .push((cmdline.clone(), stdin.clone()));
            let mut calls = self.calls.borrow_mut();
            if calls.is_empty() {
                return Err(Error::Failed {
                    program: format!("unexpected call: {cmdline}"),
                    code: None,
                    stderr: String::new(),
                    stdout: String::new(),
                });
            }
            let call = calls.remove(0);
            if call.cmdline != cmdline || call.stdin != stdin {
                return Err(Error::Failed {
                    program: format!("expected `{}`, got `{cmdline}`", call.cmdline),
                    code: None,
                    stderr: String::new(),
                    stdout: String::new(),
                });
            }
            call.result.map_err(|stderr| Error::Failed {
                program: program.to_owned(),
                code: Some(1),
                stderr,
                stdout: String::new(),
            })
        }
    }
}
