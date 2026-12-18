//! A theme change reaches the Neovim already running (ADR 0235).
//!
//! Every Neovim listens on `$XDG_RUNTIME_DIR/nvim.<pid>.<n>` (its
//! `v:servername`). Once `simurvan theme apply` has written the new
//! `nvim-theme.lua`, each of those sockets is asked, over Neovim's own
//! msgpack-RPC, to load Simurvan's colour scheme again, and only where it
//! is the one in use: a Neovim with a scheme of the person's own keeps it.
//! A socket nobody listens on any more (a Neovim that was killed) is
//! skipped; one that does not answer in time is said and left.

use std::io::{Read, Write};
use std::os::unix::fs::FileTypeExt;
use std::os::unix::net::UnixStream;
use std::path::{Path, PathBuf};
use std::time::Duration;

/// What each Neovim runs: the scheme again, only where it is Simurvan's.
pub(crate) const RELOAD: &str =
    "if vim.g.colors_name == 'simurvan' then vim.cmd.colorscheme('simurvan') end";

/// How long one Neovim has to answer.
pub(crate) const ANSWER_WITHIN: Duration = Duration::from_secs(2);

/// The Neovim server sockets in `runtime`, by name.
pub(crate) fn sockets(runtime: &Path) -> Vec<PathBuf> {
    let Ok(rd) = std::fs::read_dir(runtime) else {
        return Vec::new();
    };
    let mut out: Vec<PathBuf> = rd
        .filter_map(Result::ok)
        .filter(|e| {
            e.file_name().to_string_lossy().starts_with("nvim.")
                && e.file_type().is_ok_and(|t| t.is_socket())
        })
        .map(|e| e.path())
        .collect();
    out.sort();
    out
}

fn put_str(out: &mut Vec<u8>, s: &str) {
    let b = s.as_bytes();
    match b.len() {
        n if n < 32 => out.push(0xa0 | u8::try_from(n).unwrap_or(0)),
        n if n < 256 => {
            out.push(0xd9);
            out.push(u8::try_from(n).unwrap_or(0));
        }
        n if n < 65536 => {
            out.push(0xda);
            out.extend_from_slice(&u16::try_from(n).unwrap_or(0).to_be_bytes());
        }
        n => {
            out.push(0xdb);
            out.extend_from_slice(&u32::try_from(n).unwrap_or(u32::MAX).to_be_bytes());
        }
    }
    out.extend_from_slice(b);
}

/// The msgpack-RPC request `[0, id, "nvim_exec_lua", [code, []]]`.
pub(crate) fn exec_lua(id: u8, code: &str) -> Vec<u8> {
    let mut out = vec![0x94, 0x00, id & 0x7f];
    put_str(&mut out, "nvim_exec_lua");
    out.push(0x92);
    put_str(&mut out, code);
    out.push(0x90);
    out
}

/// Reads one msgpack string at `b[i..]`: its text and the index after it.
fn get_str(b: &[u8], i: usize) -> Option<(String, usize)> {
    let tag = *b.get(i)?;
    let (len, at) = match tag {
        0xa0..=0xbf => (usize::from(tag & 0x1f), i + 1),
        0xd9 => (usize::from(*b.get(i + 1)?), i + 2),
        0xda => (
            usize::from(u16::from_be_bytes([*b.get(i + 1)?, *b.get(i + 2)?])),
            i + 3,
        ),
        _ => return None,
    };
    let s = b.get(at..at + len)?;
    Some((String::from_utf8_lossy(s).into_owned(), at + len))
}

/// The answer to request `id`: `Ok` when it is `[1, id, nil, …]`, the
/// error's message when Neovim sent one, `None` while it is incomplete.
pub(crate) fn answer(b: &[u8], id: u8) -> Option<Result<(), String>> {
    if b.len() < 4 {
        return None;
    }
    if b[0] != 0x94 || b[1] != 0x01 || b[2] != id & 0x7f {
        return Some(Err("not an answer to the request".to_owned()));
    }
    if b[3] == 0xc0 {
        return Some(Ok(()));
    }
    // The error is [type, message].
    if b[3] == 0x92 {
        if b.len() < 6 {
            return None;
        }
        return get_str(b, 5).map(|(msg, _)| Err(msg));
    }
    Some(Err("an error from Neovim".to_owned()))
}

/// Asks the Neovim at `socket` to run [`RELOAD`]. `Ok(false)`: nobody
/// listens there any more.
pub(crate) fn recolour_one(socket: &Path, within: Duration) -> Result<bool, String> {
    let mut s = match UnixStream::connect(socket) {
        Ok(s) => s,
        Err(e)
            if matches!(
                e.kind(),
                std::io::ErrorKind::ConnectionRefused | std::io::ErrorKind::NotFound
            ) =>
        {
            return Ok(false);
        }
        Err(e) => return Err(e.to_string()),
    };
    s.set_read_timeout(Some(within))
        .map_err(|e| e.to_string())?;
    s.set_write_timeout(Some(within))
        .map_err(|e| e.to_string())?;
    s.write_all(&exec_lua(1, RELOAD))
        .map_err(|e| e.to_string())?;
    let mut got = Vec::new();
    let mut buf = [0u8; 4096];
    loop {
        match s.read(&mut buf) {
            Ok(0) => return Err("Neovim closed the connection".to_owned()),
            Ok(n) => {
                got.extend_from_slice(&buf[..n]);
                if let Some(r) = answer(&got, 1) {
                    return r.map(|()| true);
                }
            }
            Err(e)
                if matches!(
                    e.kind(),
                    std::io::ErrorKind::WouldBlock | std::io::ErrorKind::TimedOut
                ) =>
            {
                return Err(format!("no answer in {} s", within.as_secs()));
            }
            Err(e) => return Err(e.to_string()),
        }
    }
}

/// Every Neovim in `runtime` asked to draw the new colours: how many
/// answered, and the ones that could not, with why.
pub(crate) fn recolour(runtime: &Path, within: Duration) -> (usize, Vec<(PathBuf, String)>) {
    let mut done = 0;
    let mut failed = Vec::new();
    for sock in sockets(runtime) {
        match recolour_one(&sock, within) {
            Ok(true) => done += 1,
            Ok(false) => {}
            Err(why) => failed.push((sock, why)),
        }
    }
    (done, failed)
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::os::unix::net::UnixListener;

    #[test]
    fn the_request_is_msgpack_rpc() {
        let r = exec_lua(1, "x()");
        let mut want = vec![0x94, 0x00, 0x01, 0xad];
        want.extend_from_slice(b"nvim_exec_lua");
        want.extend_from_slice(&[0x92, 0xa3]);
        want.extend_from_slice(b"x()");
        want.push(0x90);
        assert_eq!(r, want);
        // RELOAD is longer than 31 bytes: a str8.
        let r = exec_lua(1, RELOAD);
        assert_eq!(r[18], 0xd9);
        assert_eq!(usize::from(r[19]), RELOAD.len());
        assert!(r.ends_with(&[b'd', 0x90]));
    }

    #[test]
    fn answers_are_read() {
        assert_eq!(answer(&[0x94, 0x01, 0x01, 0xc0, 0xc0], 1), Some(Ok(())));
        assert_eq!(answer(&[0x94, 0x01], 1), None);
        let mut e = vec![0x94, 0x01, 0x01, 0x92, 0x01, 0xa4];
        e.extend_from_slice(b"oops");
        e.push(0xc0);
        assert_eq!(answer(&e, 1), Some(Err("oops".to_owned())));
        assert!(matches!(answer(&[0x93, 0, 0, 0], 1), Some(Err(_))));
    }

    #[test]
    fn only_neovims_sockets_are_found() {
        let d = tempfile::tempdir().unwrap();
        let _a = UnixListener::bind(d.path().join("nvim.10.0")).unwrap();
        let _b = UnixListener::bind(d.path().join("other.sock")).unwrap();
        std::fs::write(d.path().join("nvim.11.0"), "").unwrap();
        assert_eq!(sockets(d.path()), vec![d.path().join("nvim.10.0")]);
        assert_eq!(sockets(&d.path().join("missing")), Vec::<PathBuf>::new());
    }

    #[test]
    fn a_running_neovim_is_asked_and_a_dead_one_skipped() {
        let d = tempfile::tempdir().unwrap();
        let live = UnixListener::bind(d.path().join("nvim.1.0")).unwrap();
        // A socket whose Neovim is gone: nobody accepts on it.
        drop(UnixListener::bind(d.path().join("nvim.2.0")).unwrap());
        let server = std::thread::spawn(move || {
            let (mut c, _) = live.accept().unwrap();
            let mut got = vec![0u8; 512];
            let n = c.read(&mut got).unwrap();
            got.truncate(n);
            c.write_all(&[0x94, 0x01, 0x01, 0xc0, 0xc0]).unwrap();
            got
        });
        let (done, failed) = recolour(d.path(), Duration::from_secs(5));
        assert_eq!((done, failed.len()), (1, 0), "{failed:?}");
        assert_eq!(server.join().unwrap(), exec_lua(1, RELOAD));
    }

    #[test]
    fn a_neovim_that_does_not_answer_is_said() {
        let d = tempfile::tempdir().unwrap();
        let _quiet = UnixListener::bind(d.path().join("nvim.3.0")).unwrap();
        let (done, failed) = recolour(d.path(), Duration::from_millis(200));
        assert_eq!(done, 0);
        assert_eq!(failed.len(), 1);
        assert!(failed[0].1.contains("no answer"), "{failed:?}");
    }
}
