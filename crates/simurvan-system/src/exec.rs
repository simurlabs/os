//! Running programs.

use crate::Error;
use std::process::{Command, Stdio};

/// Runs programs. Tests replace it with a script of expected calls.
pub trait Exec {
    /// Run and capture standard output. A non-zero exit is an error carrying
    /// standard error.
    ///
    /// # Errors
    ///
    /// Fails when the program cannot start or exits non-zero.
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error>;

    /// Run attached to this terminal (pacman's progress and questions go
    /// straight to the user) and return the exit code; a program killed by
    /// a signal reports `-1`.
    ///
    /// # Errors
    ///
    /// Fails only when the program cannot start.
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error>;

    /// Like [`Exec::output`], and each line of standard output also goes to
    /// `line` as it is written (the installer's details view). The default
    /// hands the lines over once the program has ended, which is what a
    /// script in a test gives anyway.
    ///
    /// # Errors
    ///
    /// As [`Exec::output`].
    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        let out = self.output(program, args)?;
        for l in out.lines() {
            line(l);
        }
        Ok(out)
    }

    /// Like [`Exec::output`], with `input` written to the program's standard
    /// input, which is then closed. For a secret the program reads there
    /// (`chpasswd -e` takes `user:hash` lines): an argument is in
    /// `/proc/PID/cmdline`, which every process on the machine can read
    /// while the program runs (audit IC-9). The default refuses rather than
    /// run the program without what it was meant to read: a runner of real
    /// programs, and any test double whose tests feed input, overrides it.
    ///
    /// # Errors
    ///
    /// As [`Exec::output`], and when standard input cannot be written; by
    /// default, always.
    fn output_with_input(
        &self,
        program: &str,
        args: &[&str],
        input: &[u8],
    ) -> Result<String, Error> {
        let _ = (args, input);
        Err(Error::Invalid(format!(
            "{program}: this runner cannot give a program standard input"
        )))
    }

    /// The Ctrl+C, SIGTERM or hangup (2, 15 or 1) that came while an
    /// update held them ([`crate::interrupt::hold`], ADR 0120, ADR 0154),
    /// if one did. A signal goes to
    /// the whole process and its programs at once, so it is the runner's
    /// to say; a test's script says it at the call it plays.
    fn interrupted(&self) -> Option<i32> {
        crate::interrupt::noted()
    }
}

/// Runs captured programs as [`System`] does, each stopped with everything
/// it started once it has run for the limit (audit RX-CL-11): `simurvan
/// doctor`, "safe to run anytime", waited for ever on a helper that hung
/// (a failing ESP's file system under `df`, a stuck `snapper` or D-Bus).
/// coreutils `timeout` runs the program in a process group of its own and
/// signals the whole group, then kills it two seconds later. For checks
/// that only read the machine; a run that changes it never takes a limit.
#[derive(Debug, Clone, Copy)]
pub struct Bounded(pub std::time::Duration);

/// coreutils `timeout`.
const TIMEOUT: &str = "/usr/bin/timeout";

impl Exec for Bounded {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        let secs = self.0.as_secs().max(1).to_string();
        // `--` ends `timeout`'s options; after DURATION it would be the
        // command. By its full path: a `PATH` set for the helper (a test's
        // stand-in `hyprctl`) need not hold it.
        let mut with = vec!["--kill-after=2", "--", secs.as_str(), program];
        with.extend_from_slice(args);
        match System.output(TIMEOUT, &with) {
            Ok(out) => Ok(out),
            // `timeout`'s own codes: 124 the limit, 137 the kill after
            // it, 126 and 127 the program could not be run.
            Err(Error::Failed {
                code: Some(124 | 137),
                ..
            }) => Err(Error::Failed {
                program: program.to_owned(),
                code: None,
                stderr: format!("did not finish within {secs} s and was stopped"),
            }),
            Err(Error::Failed {
                code: Some(c @ (126 | 127)),
                ..
            }) => Err(Error::Spawn {
                program: program.to_owned(),
                source: std::io::Error::from(if c == 127 {
                    std::io::ErrorKind::NotFound
                } else {
                    std::io::ErrorKind::PermissionDenied
                }),
            }),
            Err(Error::Failed { code, stderr, .. }) => Err(Error::Failed {
                program: program.to_owned(),
                code,
                stderr,
            }),
            Err(e) => Err(e),
        }
    }

    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        System.live(program, args)
    }
}

/// A program whose output is captured, with `LC_ALL=C`. While an update
/// holds Ctrl+C ([`crate::interrupt::held`], ADR 0120) it starts in a
/// process group of its own, so the terminal's Ctrl+C, sent to the
/// foreground group, does not stop a snapshot or an undo half way; it
/// never reads the terminal (its input is a pipe or nothing).
fn captured(program: &str) -> Command {
    use std::os::unix::process::CommandExt as _;
    let mut c = Command::new(program);
    c.env("LC_ALL", "C");
    if crate::interrupt::held() {
        c.process_group(0);
    }
    c
}

/// Runs real processes, with `LC_ALL=C` for captured output so parsing does
/// not depend on the user's language.
#[derive(Debug, Default, Clone, Copy)]
pub struct System;

impl Exec for System {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        let out = captured(program)
            .args(args)
            .stdin(Stdio::null())
            .output()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        if out.status.success() {
            Ok(String::from_utf8_lossy(&out.stdout).into_owned())
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: out.status.code(),
                stderr: String::from_utf8_lossy(&out.stderr).trim().to_owned(),
            })
        }
    }

    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        let status = Command::new(program)
            .args(args)
            .status()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        Ok(status.code().unwrap_or(-1))
    }

    fn output_with_input(
        &self,
        program: &str,
        args: &[&str],
        input: &[u8],
    ) -> Result<String, Error> {
        use std::io::Write as _;
        let spawn = |source| Error::Spawn {
            program: program.to_owned(),
            source,
        };
        let mut child = captured(program)
            .args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(spawn)?;
        let stdin = child.stdin.take();
        // Written on a thread of its own while the output is read here: a
        // program that writes before it has read all its input never
        // stalls on a full pipe, and neither does this one. Dropping the
        // pipe once written is the end of input the program waits for.
        let (out, written) = std::thread::scope(|s| {
            let writer = s.spawn(move || stdin.map_or(Ok(()), |mut i| i.write_all(input)));
            let out = child.wait_with_output();
            let written = writer
                .join()
                .unwrap_or_else(|_| Err(std::io::Error::other("the writing thread stopped")));
            (out, written)
        });
        let out = out.map_err(spawn)?;
        let stderr = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        match (out.status.success(), written) {
            (true, Ok(())) => Ok(String::from_utf8_lossy(&out.stdout).into_owned()),
            (true, Err(e)) => Err(Error::Failed {
                program: program.to_owned(),
                code: out.status.code(),
                stderr: format!("it ended before reading all its input ({e})"),
            }),
            (false, _) => Err(Error::Failed {
                program: program.to_owned(),
                code: out.status.code(),
                stderr,
            }),
        }
    }

    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        use std::io::{BufRead as _, Read as _};
        let mut child = captured(program)
            .args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .spawn()
            .map_err(|source| Error::Spawn {
                program: program.to_owned(),
                source,
            })?;
        // Standard error is read on its own thread, so a program that fills
        // that pipe never stalls the one read here.
        let err = child.stderr.take().map(|mut e| {
            std::thread::spawn(move || {
                let mut b = Vec::new();
                let _ = e.read_to_end(&mut b);
                b
            })
        });
        let mut all = String::new();
        if let Some(o) = child.stdout.take() {
            let mut r = std::io::BufReader::new(o);
            let mut b = Vec::new();
            loop {
                b.clear();
                match r.read_until(b'\n', &mut b) {
                    Ok(0) | Err(_) => break,
                    Ok(_) => {
                        let l = String::from_utf8_lossy(&b);
                        all.push_str(&l);
                        // A progress bar redraws with \r: its last state counts.
                        let shown = l.trim_end_matches(['\n', '\r']);
                        let shown = shown.rsplit('\r').next().unwrap_or(shown);
                        line(shown);
                    }
                }
            }
        }
        let status = child.wait().map_err(|source| Error::Spawn {
            program: program.to_owned(),
            source,
        })?;
        let stderr = err.and_then(|t| t.join().ok()).unwrap_or_default();
        if status.success() {
            Ok(all)
        } else {
            Err(Error::Failed {
                program: program.to_owned(),
                code: status.code(),
                stderr: String::from_utf8_lossy(&stderr).trim().to_owned(),
            })
        }
    }
}

/// A borrowed runner runs the same programs (a [`crate::Machine`] for a
/// mounted new system shares the installer's runner).
impl<T: Exec + ?Sized> Exec for &T {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        (**self).output(program, args)
    }
    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        (**self).live(program, args)
    }
    fn stream(
        &self,
        program: &str,
        args: &[&str],
        line: &mut dyn FnMut(&str),
    ) -> Result<String, Error> {
        (**self).stream(program, args, line)
    }
    fn output_with_input(
        &self,
        program: &str,
        args: &[&str],
        input: &[u8],
    ) -> Result<String, Error> {
        (**self).output_with_input(program, args, input)
    }
    fn interrupted(&self) -> Option<i32> {
        (**self).interrupted()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Audit RX-CL-11: a helper that hangs, and one it started holding the
    /// output, are stopped at the limit; what finishes in time is unchanged.
    #[test]
    fn a_bounded_run_stops_a_hung_helper_and_what_it_started() {
        let b = Bounded(std::time::Duration::from_secs(1));
        let start = std::time::Instant::now();
        let r = b.output("sh", &["-c", "sleep 30 & sleep 30"]);
        assert!(
            start.elapsed() < std::time::Duration::from_secs(10),
            "{:?}",
            start.elapsed()
        );
        assert!(
            matches!(&r, Err(Error::Failed { program, code: None, stderr })
                if program == "sh" && stderr.contains("did not finish within 1 s")),
            "{r:?}"
        );
        assert_eq!(
            b.output("sh", &["-c", "echo hi"]).ok().as_deref(),
            Some("hi\n")
        );
        assert!(matches!(
            b.output("sh", &["-c", "echo no >&2; exit 3"]),
            Err(Error::Failed { code: Some(3), ref stderr, .. }) if stderr == "no"
        ));
        assert!(matches!(
            b.output("simurvan-no-such-program", &[]),
            Err(Error::Spawn { ref source, .. }) if source.kind() == std::io::ErrorKind::NotFound
        ));
    }

    /// The process group of the process `stat` describes (`/proc/PID/stat`
    /// field 5, after the command's parenthesised name).
    fn pgrp(stat: &str) -> Option<String> {
        stat.rsplit_once(") ")?
            .1
            .split(' ')
            .nth(2)
            .map(str::to_owned)
    }

    /// ADR 0120: while an update holds Ctrl+C, a program it runs with
    /// captured output is in a process group of its own, which the
    /// terminal's Ctrl+C does not reach. (Without a hold it stays in this
    /// process's group; not asserted here, as another test may hold at the
    /// same time.)
    #[test]
    fn a_captured_program_gets_its_own_group_only_while_ctrl_c_is_held() {
        let own = pgrp(&std::fs::read_to_string("/proc/self/stat").unwrap_or_default());
        assert!(own.is_some(), "this process's group");
        // The child reads its own entry through /proc/self: `$$` is its pid
        // in its own PID namespace, which is not /proc's when the tests run
        // under arch-chroot (`unshare --fork --pid` after mounting /proc,
        // the aarch64 package build), so /proc/$$ named another process or
        // none. `cat` is in the group the child was started in.
        let child = || {
            System
                .output("sh", &["-c", "cat /proc/self/stat"])
                .ok()
                .and_then(|s| pgrp(&s))
        };
        let h = crate::interrupt::hold();
        let held = child();
        drop(h);
        assert!(held.is_some());
        assert_ne!(held, own, "its own group while held");
    }

    #[test]
    fn stream_hands_over_each_line_and_returns_the_whole_output() {
        let mut got = Vec::new();
        let out = System.stream(
            "sh",
            &[
                "-c",
                "printf 'one\\ntwo\\n'; printf '10%%\\r50%%\\r100%%\\n'; printf last",
            ],
            &mut |l| got.push(l.to_owned()),
        );
        assert_eq!(out.ok().as_deref(), Some("one\ntwo\n10%\r50%\r100%\nlast"));
        assert_eq!(got, ["one", "two", "100%", "last"]);
    }

    #[test]
    fn stream_fails_like_output_with_standard_error() {
        let r = System.stream("sh", &["-c", "echo out; echo why >&2; exit 3"], &mut |_| {});
        assert!(
            matches!(&r, Err(Error::Failed { code: Some(3), stderr, .. }) if stderr == "why"),
            "{r:?}"
        );
        assert!(matches!(
            System.stream("/nonexistent/program", &[], &mut |_| {}),
            Err(Error::Spawn { .. })
        ));
    }

    /// Audit IC-9: a secret reaches the program on standard input, never
    /// as an argument; the pipe is closed after it, so a program reading
    /// to the end finishes.
    #[test]
    fn output_with_input_gives_the_program_its_input_and_closes_it() {
        let out = System.output_with_input("sh", &["-c", "cat; echo end"], b"user:$6$s$h\n");
        assert_eq!(out.ok().as_deref(), Some("user:$6$s$h\nend\n"));
        // Far more than a pipe holds, with output on the way: neither side
        // waits on the other.
        let big = vec![b'x'; 1 << 20];
        let out = System.output_with_input("sh", &["-c", "wc -c; cat >/dev/null"], &big);
        assert_eq!(
            out.ok().map(|o| o.trim().to_owned()).as_deref(),
            Some("1048576")
        );
        let r =
            System.output_with_input("sh", &["-c", "cat >/dev/null; echo why >&2; exit 4"], b"x");
        assert!(
            matches!(&r, Err(Error::Failed { code: Some(4), stderr, .. }) if stderr == "why"),
            "{r:?}"
        );
    }
}
