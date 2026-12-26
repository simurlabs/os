//! The clipboard's history (ADR 0329): `simurvan clip capture` is what
//! `wl-paste --watch` runs on every copy, and `simurvan clip sweep` takes
//! away the pictures the history no longer names.
//!
//! A capture reads the copy from standard input and prints one line of
//! JSON on standard output, which the shell's Clipboard service reads:
//!
//! - `{"type":"text","kind":…,"text":…}` for words, `kind` being what the
//!   words are (`link`, `email`, `phone`, `color`, `file`, `code`,
//!   `secret` or `text`);
//! - `{"type":"image","path":…,"mime":…,"width":…,"height":…,"bytes":…}`
//!   for a picture, kept once under its own hash;
//! - `{"type":"sensitive"}` when the program that copied it marked it so
//!   (a password manager), `{"type":"clear"}` when the clipboard was
//!   emptied, and `{"type":"skip","why":…}` for what is not kept (empty,
//!   too large, a picture of a kind it cannot read).
//!
//! Nothing here is written for words: the shell keeps the history, and a
//! `secret` never reaches its file. A picture is written here, under
//! `$XDG_STATE_HOME/simurvan/clipboard/images`, readable by its owner only.

use serde_json::json;
use sha2::{Digest, Sha256};
use std::io::Read;
use std::path::{Path, PathBuf};

/// Words longer than this are not kept (they stay on the clipboard).
pub const TEXT_MAX: usize = 1 << 20;
/// Pictures larger than this are not kept.
pub const IMAGE_MAX: usize = 32 << 20;

/// The start of a key from a well-known service.
const PREFIXES: [&str; 12] = [
    "ghp_",
    "gho_",
    "ghu_",
    "ghs_",
    "github_pat_",
    "glpat-",
    "sk-",
    "xoxb-",
    "xoxp-",
    "AKIA",
    "AIza",
    "hf_",
];

/// The commands a one-line copy is code by.
const COMMANDS: [&str; 22] = [
    "sudo",
    "git",
    "cd",
    "ls",
    "cargo",
    "npm",
    "pacman",
    "yay",
    "make",
    "docker",
    "ssh",
    "curl",
    "systemctl",
    "journalctl",
    "python",
    "python3",
    "nvim",
    "rm",
    "cp",
    "mv",
    "chmod",
    "echo",
];

/// What words are, from the words alone.
pub fn kind(text: &str) -> &'static str {
    let t = text.trim();
    if t.is_empty() {
        return "text";
    }
    let one_line = !t.contains('\n');
    let lines: Vec<&str> = t.lines().map(str::trim).filter(|l| !l.is_empty()).collect();
    if !lines.is_empty() && lines.iter().all(|l| l.starts_with("file://")) {
        return "file";
    }
    if is_secret(t) {
        return "secret";
    }
    if one_line && !t.contains(' ') {
        if is_link(t) {
            return "link";
        }
        if is_email(t) {
            return "email";
        }
        if is_color(t) {
            return "color";
        }
    }
    if one_line && is_color(t) {
        return "color";
    }
    if one_line && is_phone(t) {
        return "phone";
    }
    if is_code(t) {
        return "code";
    }
    "text"
}

fn is_link(t: &str) -> bool {
    let rest = t
        .strip_prefix("https://")
        .or_else(|| t.strip_prefix("http://"))
        .or_else(|| t.strip_prefix("www."));
    match rest {
        Some(r) => {
            let host = r.split(['/', '?', '#']).next().unwrap_or("");
            host.contains('.')
                && host
                    .chars()
                    .all(|c| c.is_alphanumeric() || ".-:".contains(c))
        }
        None => false,
    }
}

fn is_email(t: &str) -> bool {
    let Some((user, host)) = t.split_once('@') else {
        return false;
    };
    !user.is_empty()
        && !host.contains('@')
        && host.contains('.')
        && !host.starts_with('.')
        && !host.ends_with('.')
        && user
            .chars()
            .all(|c| c.is_alphanumeric() || "._%+-".contains(c))
        && host
            .chars()
            .all(|c| c.is_alphanumeric() || ".-".contains(c))
}

fn is_color(t: &str) -> bool {
    if let Some(hex) = t.strip_prefix('#') {
        return [3, 4, 6, 8].contains(&hex.len()) && hex.chars().all(|c| c.is_ascii_hexdigit());
    }
    let l = t.to_ascii_lowercase();
    ["rgb(", "rgba(", "hsl(", "hsla("]
        .iter()
        .any(|p| l.starts_with(p) && l.ends_with(')') && l.len() < 40)
}

fn is_phone(t: &str) -> bool {
    let digits = t.chars().filter(char::is_ascii_digit).count();
    (7..=15).contains(&digits)
        && t.chars()
            .all(|c| c.is_ascii_digit() || " +-().".contains(c))
        && (t.starts_with('+') || t.starts_with('('))
}

/// A key, a token or a private key: kept out of sight and out of the file.
/// Known shapes first; else one long word of letters, digits and signs
/// whose characters are as varied as a random key's.
pub fn is_secret(t: &str) -> bool {
    if t.contains("-----BEGIN") && t.contains("PRIVATE KEY-----") {
        return true;
    }
    if t.contains(char::is_whitespace) || t.len() < 20 {
        return false;
    }
    // A JSON Web Token: three dot-separated base64url parts, the first a
    // JSON object ("eyJ"), at any length (CodeRabbit on #388).
    if t.starts_with("eyJ")
        && t.split('.').count() == 3
        && t.chars()
            .all(|c| c.is_ascii_alphanumeric() || "-_.=".contains(c))
    {
        return true;
    }
    if t.len() > 1024 {
        return false;
    }
    if PREFIXES.iter().any(|p| t.starts_with(p)) {
        return true;
    }
    // A link, an address, a path or a plain number is not a key.
    if t.contains("://")
        || t.contains('@')
        || t.contains('/')
        || t.chars().all(|c| c.is_ascii_digit())
    {
        return false;
    }
    if t.len() < 24 {
        return false;
    }
    let classes = [
        t.chars().any(|c| c.is_ascii_lowercase()),
        t.chars().any(|c| c.is_ascii_uppercase()),
        t.chars().any(|c| c.is_ascii_digit()),
        t.chars().any(|c| !c.is_ascii_alphanumeric()),
    ];
    classes.iter().filter(|&&c| c).count() >= 3 && entropy(t) >= 3.5 && mixing(t) >= 0.3
}

/// How often the next character is of another kind (lower, upper, digit,
/// sign): a random key changes kind every few characters, a name such as
/// `simurvan_clipboard_history_v1` only at its joins.
fn mixing(t: &str) -> f64 {
    let class = |c: char| match c {
        'a'..='z' => 0,
        'A'..='Z' => 1,
        '0'..='9' => 2,
        _ => 3,
    };
    let cs: Vec<u8> = t.chars().map(class).collect();
    let changes = cs.windows(2).filter(|w| w[0] != w[1]).count();
    count(changes) / count(cs.len().max(1))
}

/// A count as a float; words here are at most a few thousand characters.
fn count(n: usize) -> f64 {
    f64::from(u32::try_from(n).unwrap_or(u32::MAX))
}

/// Shannon entropy in bits per character.
fn entropy(t: &str) -> f64 {
    let mut counts = std::collections::HashMap::new();
    for c in t.chars() {
        *counts.entry(c).or_insert(0usize) += 1;
    }
    let n = count(t.chars().count());
    counts
        .values()
        .map(|&k| {
            let p = count(k) / n;
            -p * p.log2()
        })
        .sum()
}

fn is_code(t: &str) -> bool {
    let lines: Vec<&str> = t.lines().collect();
    if lines.len() == 1 {
        let l = t.trim_start_matches("$ ").trim();
        let first = l.split_whitespace().next().unwrap_or("");
        return COMMANDS.contains(&first) && l.contains(' ');
    }
    let codeish = lines
        .iter()
        .filter(|l| {
            let s = l.trim_end();
            s.starts_with("    ")
                || s.starts_with('\t')
                || s.ends_with(';')
                || s.ends_with('{')
                || s.ends_with('}')
        })
        .count();
    codeish * 3 >= lines.len()
}

/// A picture's kind and size from its first bytes: PNG, JPEG, GIF, WebP,
/// BMP. None for anything else.
pub fn image_size(b: &[u8]) -> Option<(&'static str, u32, u32)> {
    let be16 = |i: usize| Some(u32::from(u16::from_be_bytes([*b.get(i)?, *b.get(i + 1)?])));
    let le16 = |i: usize| Some(u32::from(u16::from_le_bytes([*b.get(i)?, *b.get(i + 1)?])));
    let be32 = |i: usize| Some(u32::from_be_bytes(b.get(i..i + 4)?.try_into().ok()?));
    let le32 = |i: usize| Some(u32::from_le_bytes(b.get(i..i + 4)?.try_into().ok()?));
    if b.starts_with(b"\x89PNG\r\n\x1a\n") && b.get(12..16) == Some(b"IHDR") {
        return Some(("image/png", be32(16)?, be32(20)?));
    }
    if b.starts_with(b"GIF87a") || b.starts_with(b"GIF89a") {
        return Some(("image/gif", le16(6)?, le16(8)?));
    }
    if b.starts_with(b"BM") {
        // A top-down picture gives its height as a negative number.
        return Some((
            "image/bmp",
            le32(18)?,
            le32(22)?.cast_signed().unsigned_abs(),
        ));
    }
    if b.starts_with(b"RIFF") && b.get(8..12) == Some(b"WEBP") {
        return match b.get(12..16)? {
            b"VP8 " => Some(("image/webp", le16(26)? & 0x3fff, le16(28)? & 0x3fff)),
            b"VP8L" => {
                let v = le32(21)?;
                Some(("image/webp", (v & 0x3fff) + 1, ((v >> 14) & 0x3fff) + 1))
            }
            b"VP8X" => {
                let w = u32::from_le_bytes([*b.get(24)?, *b.get(25)?, *b.get(26)?, 0]) + 1;
                let h = u32::from_le_bytes([*b.get(27)?, *b.get(28)?, *b.get(29)?, 0]) + 1;
                Some(("image/webp", w, h))
            }
            _ => None,
        };
    }
    if b.starts_with(&[0xff, 0xd8]) {
        let mut i = 2;
        while i + 9 < b.len() {
            if b[i] != 0xff {
                return None;
            }
            let marker = b[i + 1];
            if marker == 0xff {
                i += 1;
                continue;
            }
            let len = usize::try_from(be16(i + 2)?).ok()?;
            // Every start-of-frame marker but DHT (C4), JPG (C8), DAC (CC).
            if (0xc0..=0xcf).contains(&marker) && ![0xc4, 0xc8, 0xcc].contains(&marker) {
                return Some(("image/jpeg", be16(i + 7)?, be16(i + 5)?));
            }
            i += 2 + len;
        }
    }
    None
}

/// Where pictures are kept: `$XDG_STATE_HOME/simurvan/clipboard/images`.
pub fn images_dir() -> Option<PathBuf> {
    let state = std::env::var_os("XDG_STATE_HOME")
        .filter(|s| !s.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/state")))?;
    Some(state.join("simurvan/clipboard/images"))
}

/// The line a copy turns into. `what` is `text` or `image`; `state` is
/// `$CLIPBOARD_STATE` as wl-paste sets it; `dir` is where a picture goes.
pub fn capture(what: &str, state: &str, input: &mut dyn Read, dir: &Path) -> serde_json::Value {
    match state {
        "sensitive" => return json!({ "type": "sensitive" }),
        "nil" | "clear" => return json!({ "type": "clear" }),
        _ => {}
    }
    let limit = if what == "image" { IMAGE_MAX } else { TEXT_MAX };
    let mut bytes = Vec::new();
    // One byte past the limit tells "too large" from "exactly the limit".
    if input
        .take(limit as u64 + 1)
        .read_to_end(&mut bytes)
        .is_err()
    {
        return json!({ "type": "skip", "why": "unreadable" });
    }
    if bytes.is_empty() {
        return json!({ "type": "skip", "why": "empty" });
    }
    if bytes.len() > limit {
        return json!({ "type": "skip", "why": "large" });
    }
    if what == "image" {
        return keep_image(&bytes, dir);
    }
    let mut text = String::from_utf8_lossy(&bytes).replace('\0', "");
    if text.trim().is_empty() {
        return json!({ "type": "skip", "why": "empty" });
    }
    let k = kind(&text);
    // Files are kept one per line (text/uri-list writes CRLF), so the copy
    // a file manager offers as a list and as words is one entry.
    if k == "file" {
        text = text.replace("\r\n", "\n");
    }
    // `files` is the watcher for text/uri-list: the copy was files, and
    // goes back as files (CodeRabbit on #388). Words that only look like
    // file links stay words.
    if what == "files" {
        if k != "file" {
            return json!({ "type": "skip", "why": "not-files" });
        }
        return json!({ "type": "text", "kind": k, "mime": "text/uri-list", "text": text });
    }
    json!({ "type": "text", "kind": k, "text": text })
}

fn keep_image(bytes: &[u8], dir: &Path) -> serde_json::Value {
    let Some((mime, width, height)) = image_size(bytes) else {
        return json!({ "type": "skip", "why": "unknown-image" });
    };
    let ext = mime.trim_start_matches("image/").replace("jpeg", "jpg");
    let hash = format!("{:x}", Sha256::digest(bytes));
    let path = dir.join(format!("{hash}.{ext}"));
    if let Err(e) = write_private(dir, &path, bytes) {
        return json!({ "type": "skip", "why": format!("write: {e}") });
    }
    json!({
        "type": "image",
        "path": path.to_string_lossy(),
        "mime": mime,
        "width": width,
        "height": height,
        "bytes": bytes.len(),
    })
}

/// Writes a picture readable by its owner only, whole or not at all.
fn write_private(dir: &Path, path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    use std::os::unix::fs::{DirBuilderExt, OpenOptionsExt, PermissionsExt};
    std::fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(dir)?;
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))?;
    if path.exists() {
        // The same picture again: new to the sweep, which leaves alone what
        // is younger than a minute, until the history names it again
        // (CodeRabbit on #388).
        return std::fs::File::options()
            .write(true)
            .open(path)?
            .set_modified(std::time::SystemTime::now());
    }
    let tmp = dir.join(format!(".{}.part", std::process::id()));
    let written = (|| {
        let mut f = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(true)
            .mode(0o600)
            .open(&tmp)?;
        f.write_all(bytes)?;
        f.sync_all()?;
        std::fs::rename(&tmp, path)
    })();
    // A picture not written whole leaves nothing behind (CodeRabbit on #388).
    if written.is_err() {
        let _ = std::fs::remove_file(&tmp);
    }
    written
}

/// The pictures in `dir` that `history` (the shell's history file) no
/// longer names and that are older than a minute (a copy being kept right
/// now is never taken). Returns how many went.
pub fn sweep(history: &str, dir: &Path, now: std::time::SystemTime) -> usize {
    let Ok(v) = serde_json::from_str::<serde_json::Value>(history) else {
        return 0;
    };
    let Some(entries) = v.get("entries").and_then(|e| e.as_array()) else {
        return 0;
    };
    let named: std::collections::HashSet<&str> = entries
        .iter()
        .filter_map(|e| e.get("path").and_then(|p| p.as_str()))
        .collect();
    let Ok(list) = std::fs::read_dir(dir) else {
        return 0;
    };
    let mut gone = 0;
    for f in list.flatten() {
        let p = f.path();
        let name = f.file_name();
        if name.to_string_lossy().starts_with('.') || named.contains(p.to_string_lossy().as_ref()) {
            continue;
        }
        let old = f
            .metadata()
            .and_then(|m| m.modified())
            .ok()
            .and_then(|m| now.duration_since(m).ok())
            .is_some_and(|d| d.as_secs() >= 60);
        if old && f.file_type().is_ok_and(|t| t.is_file()) && std::fs::remove_file(&p).is_ok() {
            gone += 1;
        }
    }
    gone
}

fn out(v: &serde_json::Value) -> std::process::ExitCode {
    match crate::emit(&format!("{v}\n")) {
        Ok(()) => std::process::ExitCode::SUCCESS,
        Err(code) => code,
    }
}

pub fn capture_cmd(what: &str) -> std::process::ExitCode {
    let Some(dir) = images_dir() else {
        return out(&json!({ "type": "skip", "why": "no-home" }));
    };
    let state = std::env::var("CLIPBOARD_STATE").unwrap_or_default();
    out(&capture(what, &state, &mut std::io::stdin().lock(), &dir))
}

pub fn sweep_cmd(history: &Path) -> std::process::ExitCode {
    let Some(dir) = images_dir() else {
        return std::process::ExitCode::SUCCESS;
    };
    let text = std::fs::read_to_string(history).unwrap_or_default();
    let gone = sweep(&text, &dir, std::time::SystemTime::now());
    out(&json!({ "removed": gone }))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::os::unix::fs::PermissionsExt;

    #[test]
    fn kinds() {
        assert_eq!(kind("https://github.com/simurlabs/os/pull/387"), "link");
        assert_eq!(kind("www.example.org"), "link");
        assert_eq!(kind("http://localhost"), "text");
        assert_eq!(kind("itscallssh@gmail.com"), "email");
        assert_eq!(kind("#3FB6A8"), "color");
        assert_eq!(kind("#fff"), "color");
        assert_eq!(kind("rgb(63, 182, 168)"), "color");
        assert_eq!(kind("#beef-cafe"), "text");
        assert_eq!(kind("+98 914 123 4567"), "phone");
        assert_eq!(kind("2026"), "text");
        assert_eq!(kind("file:///home/s/a.md\nfile:///home/s/b.md"), "file");
        assert_eq!(kind("git merge --no-ff origin/main"), "code");
        assert_eq!(kind("fn main() {\n    println!(\"hi\");\n}"), "code");
        assert_eq!(kind("Islamic Azad University, Tabriz"), "text");
        assert_eq!(kind("سلام سامان، فردا ساعت ده جلسه داریم."), "text");
        assert_eq!(kind("   "), "text");
    }

    #[test]
    fn secrets() {
        assert!(is_secret("ghp_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"));
        assert!(is_secret("sk-proj-Xy7Qw2Er4Ty6Ui8Op0As3Df5Gh7Jk9Lz"));
        assert!(is_secret("AKIAIOSFODNN7EXAMPLE"));
        assert!(is_secret(
            "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.c2lnbmF0dXJl"
        ));
        // CodeRabbit on #388: a long token is still a token.
        let long = format!(
            "eyJhbGciOiJSUzI1NiJ9.{}.{}",
            "eyJ".repeat(400),
            "c2ln".repeat(100)
        );
        assert!(long.len() > 1024 && is_secret(&long));
        assert!(is_secret(
            "-----BEGIN OPENSSH PRIVATE KEY-----\nb3Blbg==\n-----END OPENSSH PRIVATE KEY-----"
        ));
        assert!(is_secret("Tr0ub4dor&3xK9#mPq2$vLw8!zR"));
        assert_eq!(kind("ghp_aB3dE5fG7hJ9kL1mN3pQ5rS7tU9vW1xY3z"), "secret");
        // Not keys: a commit hash, a path, a link, a sentence, a number.
        assert!(!is_secret("606cec74a1b2c3d4e5f60718293a4b5c6d7e8f90"));
        assert!(!is_secret("/workspace/work/os/crates/simurvan-cli/src"));
        assert!(!is_secret("https://github.com/simurlabs/os/pull/387?x=Ab1"));
        assert!(!is_secret("the boot screen says what it asks"));
        assert!(!is_secret("123456789012345678901234567890"));
        assert!(!is_secret("simurvan_clipboard_history_v1"));
        assert!(!is_secret("ClipboardLogic_fromCapture2026"));
        assert!(!is_secret("feat-boot-passphrase-ADR-0328"));
    }

    #[test]
    fn image_sizes() {
        let mut png = b"\x89PNG\r\n\x1a\n\0\0\0\x0dIHDR".to_vec();
        png.extend_from_slice(&1920u32.to_be_bytes());
        png.extend_from_slice(&1080u32.to_be_bytes());
        assert_eq!(image_size(&png), Some(("image/png", 1920, 1080)));
        let gif = b"GIF89a\x40\x01\xf0\x00".to_vec();
        assert_eq!(image_size(&gif), Some(("image/gif", 320, 240)));
        // JPEG: SOI, an APP0 of 16 bytes, then SOF0 with 800 x 1200.
        let mut jpg = vec![0xff, 0xd8, 0xff, 0xe0, 0x00, 0x10];
        jpg.extend_from_slice(&[0; 14]);
        jpg.extend_from_slice(&[0xff, 0xc0, 0x00, 0x11, 0x08, 0x04, 0xb0, 0x03, 0x20, 0x03]);
        jpg.extend_from_slice(&[0; 8]);
        assert_eq!(image_size(&jpg), Some(("image/jpeg", 800, 1200)));
        let mut bmp = b"BM".to_vec();
        bmp.extend_from_slice(&[0; 16]);
        bmp.extend_from_slice(&64u32.to_le_bytes());
        bmp.extend_from_slice(&(-48i32).to_le_bytes());
        assert_eq!(image_size(&bmp), Some(("image/bmp", 64, 48)));
        assert_eq!(image_size(b"not a picture at all"), None);
        assert_eq!(image_size(b"\x89PNG"), None);
    }

    #[test]
    fn captures() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let images = dir.path().join("images");
        let line =
            |what: &str, state: &str, input: &[u8]| capture(what, state, &mut &input[..], &images);
        assert_eq!(line("text", "sensitive", b"hunter2")["type"], "sensitive");
        assert_eq!(line("text", "nil", b"")["type"], "clear");
        assert_eq!(line("text", "data", b"")["why"], "empty");
        assert_eq!(line("text", "data", b" \n ")["why"], "empty");
        let t = line("text", "data", b"https://example.org/a");
        assert_eq!(
            (t["type"].as_str(), t["kind"].as_str()),
            (Some("text"), Some("link"))
        );
        let big = vec![b'a'; TEXT_MAX + 1];
        assert_eq!(line("text", "data", &big)["why"], "large");
        let exact = vec![b'a'; TEXT_MAX];
        assert_eq!(line("text", "data", &exact)["type"], "text");
        assert_eq!(
            line("image", "data", b"plain words")["why"],
            "unknown-image"
        );
        let mut png = b"\x89PNG\r\n\x1a\n\0\0\0\x0dIHDR".to_vec();
        png.extend_from_slice(&2u32.to_be_bytes());
        png.extend_from_slice(&3u32.to_be_bytes());
        let img = line("image", "data", &png);
        assert_eq!(
            (img["width"].as_u64(), img["height"].as_u64()),
            (Some(2), Some(3))
        );
        let path = PathBuf::from(img["path"].as_str().ok_or("no path")?);
        assert_eq!(std::fs::read(&path)?, png);
        assert_eq!(
            std::fs::metadata(&path)?.permissions().mode() & 0o777,
            0o600
        );
        assert_eq!(
            std::fs::metadata(&images)?.permissions().mode() & 0o777,
            0o700
        );
        // The same picture twice is one file, and new again to the sweep.
        let old = std::time::SystemTime::now() - std::time::Duration::from_secs(600);
        std::fs::File::options()
            .write(true)
            .open(&path)?
            .set_modified(old)?;
        assert_eq!(line("image", "data", &png)["path"], img["path"]);
        assert_eq!(std::fs::read_dir(&images)?.count(), 1);
        assert!(std::fs::metadata(&path)?.modified()?.elapsed()?.as_secs() < 60);
        // Files from the uri-list watcher go back as files, one per line;
        // words that are not files are not taken by it.
        let f = line(
            "files",
            "data",
            b"file:///home/s/a.md\r\nfile:///home/s/b.md\r\n",
        );
        assert_eq!(
            (f["kind"].as_str(), f["mime"].as_str()),
            (Some("file"), Some("text/uri-list"))
        );
        assert_eq!(f["text"], "file:///home/s/a.md\nfile:///home/s/b.md\n");
        assert_eq!(line("files", "data", b"just words")["why"], "not-files");
        let w = line(
            "text",
            "data",
            b"file:///home/s/a.md\r\nfile:///home/s/b.md\r\n",
        );
        assert_eq!(w["text"], f["text"]);
        assert!(w.get("mime").is_none());
        Ok(())
    }

    #[test]
    fn a_failed_write_leaves_nothing() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        // The target's folder is a file: the rename fails after the part
        // was written.
        std::fs::write(dir.path().join("y.png"), b"x")?;
        assert!(write_private(dir.path(), &dir.path().join("y.png/z"), b"data").is_err());
        let parts = std::fs::read_dir(dir.path())?
            .flatten()
            .filter(|e| e.file_name().to_string_lossy().ends_with(".part"))
            .count();
        assert_eq!(parts, 0);
        Ok(())
    }

    #[test]
    fn sweeps() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let keep = dir.path().join("a.png");
        let drop = dir.path().join("b.png");
        let hidden = dir.path().join(".1.part");
        for p in [&keep, &drop, &hidden] {
            std::fs::write(p, b"x")?;
        }
        let history =
            json!({ "entries": [{ "path": keep.to_string_lossy() }, { "text": "words" }] })
                .to_string();
        let later = std::time::SystemTime::now() + std::time::Duration::from_secs(120);
        // A minute has not passed: nothing goes.
        assert_eq!(sweep(&history, dir.path(), std::time::SystemTime::now()), 0);
        assert_eq!(sweep(&history, dir.path(), later), 1);
        assert!(keep.exists() && !drop.exists() && hidden.exists());
        // A history that does not read takes nothing away.
        std::fs::write(&drop, b"x")?;
        assert_eq!(sweep("{ broken", dir.path(), later), 0);
        assert_eq!(sweep("{}", dir.path(), later), 0);
        assert!(drop.exists());
        Ok(())
    }
}
