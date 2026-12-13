//! A scripted [`Exec`] for tests: every call must be expected, in order.

use crate::{Error, Exec};
use std::cell::RefCell;

pub enum Reply {
    Out(String),
    Fail(String),
    Code(i32),
    /// Run a side effect (simulate what the program does to files), then
    /// answer with the inner reply.
    Effect(Box<dyn Fn()>, Box<Reply>),
    /// A held signal (2 Ctrl+C, 15 SIGTERM) comes while the program runs
    /// ([`Exec::interrupted`] says it from then on), then the inner reply.
    Signal(i32, Box<Reply>),
}

#[derive(Default)]
pub struct Script {
    pub calls: RefCell<Vec<(String, Reply)>>,
    pub seen: RefCell<Vec<String>>,
    /// The held signal a [`Reply::Signal`] played, if one did.
    pub signal: std::cell::Cell<Option<i32>>,
}

impl std::fmt::Debug for Script {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Script")
    }
}

impl Script {
    pub fn out(self, cmd: &str, out: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((cmd.to_owned(), Reply::Out(out.to_owned())));
        self
    }
    pub fn fail(self, cmd: &str, stderr: &str) -> Self {
        self.calls
            .borrow_mut()
            .push((cmd.to_owned(), Reply::Fail(stderr.to_owned())));
        self
    }
    pub fn code(self, cmd: &str, code: i32) -> Self {
        self.calls
            .borrow_mut()
            .push((cmd.to_owned(), Reply::Code(code)));
        self
    }
    pub fn effect(self, cmd: &str, f: impl Fn() + 'static, then: Reply) -> Self {
        self.calls
            .borrow_mut()
            .push((cmd.to_owned(), Reply::Effect(Box::new(f), Box::new(then))));
        self
    }
    /// The program `cmd` gets the held signal `sig` while it runs, then
    /// answers `then`.
    pub fn signal(self, cmd: &str, sig: i32, then: Reply) -> Self {
        self.calls
            .borrow_mut()
            .push((cmd.to_owned(), Reply::Signal(sig, Box::new(then))));
        self
    }
    /// Expect a call that starts with `prefix` (the rest is not known in
    /// advance, such as a name made from a hash).
    pub fn any_out(self, prefix: &str, out: &str) -> Self {
        self.out(&format!("{prefix}*"), out)
    }
    pub fn any_fail(self, prefix: &str, stderr: &str) -> Self {
        self.fail(&format!("{prefix}*"), stderr)
    }
    /// Every expected call was made.
    pub fn done(&self) -> bool {
        self.calls.borrow().is_empty()
    }
    pub fn seen(&self) -> Vec<String> {
        self.seen.borrow().clone()
    }

    fn next(&self, program: &str, args: &[&str]) -> Result<Reply, Error> {
        let cmd = std::iter::once(program)
            .chain(args.iter().copied())
            .collect::<Vec<_>>()
            .join(" ");
        self.seen.borrow_mut().push(cmd.clone());
        let mut calls = self.calls.borrow_mut();
        if calls.is_empty() {
            return Err(Error::Invalid(format!("unexpected call: {cmd}")));
        }
        let (want, reply) = calls.remove(0);
        let matches = want
            .strip_suffix('*')
            .map_or(want == cmd, |prefix| cmd.starts_with(prefix));
        if !matches {
            return Err(Error::Invalid(format!("expected `{want}`, got `{cmd}`")));
        }
        drop(calls);
        Ok(self.resolve(reply))
    }

    fn resolve(&self, r: Reply) -> Reply {
        match r {
            Reply::Effect(f, then) => {
                f();
                self.resolve(*then)
            }
            Reply::Signal(sig, then) => {
                self.signal.set(Some(sig));
                self.resolve(*then)
            }
            other => other,
        }
    }
}

impl Exec for Script {
    fn output(&self, program: &str, args: &[&str]) -> Result<String, Error> {
        match self.next(program, args)? {
            Reply::Out(s) => Ok(s),
            Reply::Code(0) => Ok(String::new()),
            Reply::Fail(stderr) => Err(Error::Failed {
                program: program.to_owned(),
                code: Some(1),
                stderr,
            }),
            Reply::Code(c) => Err(Error::Failed {
                program: program.to_owned(),
                code: Some(c),
                stderr: String::new(),
            }),
            Reply::Effect(..) | Reply::Signal(..) => Err(Error::Invalid("nested effect".into())),
        }
    }

    fn live(&self, program: &str, args: &[&str]) -> Result<i32, Error> {
        match self.next(program, args)? {
            Reply::Code(c) => Ok(c),
            Reply::Out(_) => Ok(0),
            Reply::Fail(_) => Ok(1),
            Reply::Effect(..) | Reply::Signal(..) => Err(Error::Invalid("nested effect".into())),
        }
    }

    fn interrupted(&self) -> Option<i32> {
        self.signal.get()
    }
}
