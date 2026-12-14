//! `system-files`: the read-only system part of the desktop is unchanged.
//!
//! The installer seals `/usr/share/simurvan` (Hyprland, hypridle, the shell,
//! theme JSON): root owns it, nobody else can write it, and
//! `MANIFEST.sha256` lists every file with its checksum. This check
//! recomputes them. It detects accidental edits and partial updates; it is
//! not a defense against root, who can rewrite the manifest too.
//!
//! Two parts must be real copies where another tool reads them (ADR 0028):
//! the Plymouth theme and the console fonts, which mkinitcpio puts into the
//! initramfs. Each copy is checked against its sealed source in `boot/`
//! and `fonts/`.

use crate::{CheckResult, Host, fail, pass, warn};
use sha2::{Digest, Sha256};
use std::fmt::Write as _;
use std::io::Read;
use std::path::Path;

pub(crate) const DIR: &str = "/usr/share/simurvan";
const ID: &str = "system-files";
/// Sealed source, the copy's directory, and which file names count.
const COPIES: [(&str, &str, &str); 2] = [
    ("boot/plymouth", "/usr/share/plymouth/themes/simurvan", ""),
    ("fonts", "/usr/share/kbd/consolefonts", ".psf.gz"),
];

/// Copies that differ from their sealed source: "copy of fonts/x: changed".
fn copies(host: &Host, dir: &Path) -> (usize, Vec<String>) {
    let mut n = 0;
    let mut problems = Vec::new();
    for (src, dst, suffix) in COPIES {
        let Ok(rd) = std::fs::read_dir(dir.join(src)) else {
            continue;
        };
        let mut files: Vec<String> = rd
            .filter_map(Result::ok)
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|f| f.ends_with(suffix))
            .collect();
        files.sort();
        for f in files {
            n += 1;
            let want = sha256_file(&dir.join(src).join(&f));
            let got = sha256_file(&host.path(dst).join(&f));
            match (want, got) {
                (Ok(a), Ok(b)) if a == b => {}
                (Ok(_), Ok(_)) => problems.push(format!("copy of {src}/{f} in {dst}: changed")),
                (_, Err(_)) => problems.push(format!("copy of {src}/{f} in {dst}: missing")),
                (Err(e), _) => problems.push(format!("{src}/{f}: unreadable: {e}")),
            }
        }
    }
    (n, problems)
}

fn sha256_file(path: &Path) -> std::io::Result<String> {
    let mut f = std::fs::File::open(path)?;
    let mut hasher = Sha256::new();
    let mut buf = vec![0u8; 16 * 1024];
    loop {
        let n = f.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    let mut out = String::with_capacity(64);
    for b in hasher.finalize() {
        let _ = write!(out, "{b:02x}");
    }
    Ok(out)
}

/// Problems with one file, if any: missing, changed, writable by others,
/// or (when `check_owner`) not owned by root.
fn inspect(path: &Path, want: &str, check_owner: bool) -> Option<String> {
    use std::os::unix::fs::MetadataExt;
    let Ok(meta) = std::fs::symlink_metadata(path) else {
        return Some("missing".into());
    };
    if !meta.file_type().is_file() {
        return Some("not a regular file".into());
    }
    if meta.mode() & 0o022 != 0 {
        return Some(format!(
            "writable by others (mode {:o})",
            meta.mode() & 0o777
        ));
    }
    if check_owner && meta.uid() != 0 {
        return Some(format!("owned by uid {}, not root", meta.uid()));
    }
    match sha256_file(path) {
        Ok(got) if got == want => None,
        Ok(_) => Some("changed".into()),
        Err(e) => Some(format!("unreadable: {e}")),
    }
}

pub(crate) fn check(host: &Host, check_owner: bool) -> CheckResult {
    let dir = host.path(DIR);
    let Some(manifest) = host.read(&format!("{DIR}/MANIFEST.sha256")) else {
        return warn(
            ID,
            format!("{DIR} is not sealed (no MANIFEST.sha256)"),
            "expected on systems installed from the simurvan ISO; nothing to do elsewhere",
        );
    };

    let mut problems: Vec<String> = Vec::new();
    let mut count = 0usize;
    for (n, line) in manifest.lines().enumerate() {
        if line.trim().is_empty() {
            continue;
        }
        // sha256sum format: 64 hex chars, two spaces (or " *"), path.
        // A damaged line can put a multibyte character across byte 64; that
        // is a malformed line to report, never a reason to panic.
        let Some((hash, rest)) = line.split_at_checked(line.len().min(64)) else {
            problems.push(format!("MANIFEST.sha256 line {} is malformed", n + 1));
            continue;
        };
        let rel = rest.trim_start_matches([' ', '*']);
        let valid_hash = hash.len() == 64 && hash.bytes().all(|b| b.is_ascii_hexdigit());
        let rel_path = Path::new(rel);
        let safe = !rel.is_empty()
            && !rel_path.is_absolute()
            && !rel_path
                .components()
                .any(|c| matches!(c, std::path::Component::ParentDir));
        if !valid_hash || !safe {
            problems.push(format!("MANIFEST.sha256 line {} is malformed", n + 1));
            continue;
        }
        count += 1;
        let rel = rel.trim_start_matches("./");
        if let Some(why) = inspect(&dir.join(rel), &hash.to_ascii_lowercase(), check_owner) {
            problems.push(format!("{rel}: {why}"));
        }
    }

    let (ncopies, bad_copies) = copies(host, &dir);
    problems.extend(bad_copies);

    if problems.is_empty() {
        let mut summary = format!("{count} files in {DIR} match the manifest");
        if ncopies > 0 {
            let _ = write!(summary, ", and {ncopies} copies their source");
        }
        pass(ID, summary)
    } else {
        let shown: Vec<_> = problems.iter().take(5).cloned().collect();
        let more = problems.len().saturating_sub(shown.len());
        let mut summary = format!(
            "{} of {count} files differ: {}",
            problems.len(),
            shown.join("; ")
        );
        if more > 0 {
            let _ = write!(summary, "; and {more} more");
        }
        fail(
            ID,
            summary,
            "put your changes in ~/.config (they override the system part); reinstall the package to restore it (sudo pacman -S simurvan)",
        )
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::expect_used)]
    use super::*;
    use crate::Status;
    use std::os::unix::fs::PermissionsExt;

    fn host(root: &Path) -> Host {
        Host {
            root: root.to_owned(),
            path_dirs: vec![],
            config_path: None,
            config_owner: None,
            arch: simurvan_system::Arch::X86_64,
        }
    }

    fn seal(root: &Path, files: &[(&str, &str)]) {
        let d = root.join("usr/share/simurvan");
        let mut manifest = String::new();
        for (name, body) in files {
            let p = d.join(name);
            std::fs::create_dir_all(p.parent().expect("parent")).expect("mkdir");
            std::fs::write(&p, body).expect("write");
            std::fs::set_permissions(&p, std::fs::Permissions::from_mode(0o644)).expect("chmod");
            let h = sha256_file(&p).expect("hash");
            let _ = writeln!(manifest, "{h}  ./{name}");
        }
        std::fs::write(d.join("MANIFEST.sha256"), manifest).expect("manifest");
    }

    #[test]
    fn known_digest() {
        let t = tempfile::tempdir().expect("tmp");
        let p = t.path().join("abc");
        std::fs::write(&p, "abc").expect("write");
        assert_eq!(
            sha256_file(&p).expect("hash"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn unsealed_is_a_warning() {
        let t = tempfile::tempdir().expect("tmp");
        assert_eq!(check(&host(t.path()), false).status, Status::Warn);
    }

    #[test]
    fn intact_files_pass() {
        let t = tempfile::tempdir().expect("tmp");
        seal(
            t.path(),
            &[("hypr/simurvan.lua", "x"), ("shell/shell.qml", "y")],
        );
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("2 files"));
    }

    #[test]
    fn edited_missing_and_writable_files_fail() {
        let t = tempfile::tempdir().expect("tmp");
        seal(t.path(), &[("a", "1"), ("b", "2"), ("c", "3")]);
        let d = t.path().join("usr/share/simurvan");
        std::fs::write(d.join("a"), "changed").expect("write");
        std::fs::remove_file(d.join("b")).expect("rm");
        std::fs::set_permissions(d.join("c"), std::fs::Permissions::from_mode(0o666))
            .expect("chmod");
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("a: changed"), "{}", r.summary);
        assert!(r.summary.contains("b: missing"), "{}", r.summary);
        assert!(r.summary.contains("c: writable by others"), "{}", r.summary);
    }

    #[test]
    fn copies_must_match_their_sealed_source() {
        let t = tempfile::tempdir().expect("tmp");
        seal(
            t.path(),
            &[
                ("boot/plymouth/simurvan.script", "s"),
                ("fonts/simurvan-16.psf.gz", "f"),
            ],
        );
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("copy of boot/plymouth/simurvan.script in /usr/share/plymouth/themes/simurvan: missing"), "{r}");
        let ply = t.path().join("usr/share/plymouth/themes/simurvan");
        let kbd = t.path().join("usr/share/kbd/consolefonts");
        std::fs::create_dir_all(&ply).expect("mkdir");
        std::fs::create_dir_all(&kbd).expect("mkdir");
        std::fs::write(ply.join("simurvan.script"), "s").expect("write");
        std::fs::write(kbd.join("simurvan-16.psf.gz"), "f").expect("write");
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Pass, "{r}");
        assert!(r.summary.contains("and 2 copies their source"), "{r}");
        std::fs::write(kbd.join("simurvan-16.psf.gz"), "other").expect("write");
        let r = check(&host(t.path()), false);
        assert!(
            r.summary.contains(
                "copy of fonts/simurvan-16.psf.gz in /usr/share/kbd/consolefonts: changed"
            ),
            "{r}"
        );
    }

    #[test]
    fn manifest_cannot_point_outside() {
        let t = tempfile::tempdir().expect("tmp");
        let d = t.path().join("usr/share/simurvan");
        std::fs::create_dir_all(&d).expect("mkdir");
        let h = "0".repeat(64);
        std::fs::write(
            d.join("MANIFEST.sha256"),
            format!("{h}  ../../etc/passwd\n{h}  /etc/shadow\n"),
        )
        .expect("write");
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Fail);
        assert!(r.summary.contains("malformed"));
    }

    #[test]
    fn a_multibyte_character_across_the_hash_is_malformed_not_a_panic() {
        // A damaged line whose 64th byte falls inside "é": the check must
        // report it, since finding damage is what this check is for.
        let t = tempfile::tempdir().expect("tmp");
        let d = t.path().join("usr/share/simurvan");
        std::fs::create_dir_all(&d).expect("mkdir");
        let line = format!("{}\u{e9}  x\n", "a".repeat(63));
        std::fs::write(d.join("MANIFEST.sha256"), line).expect("write");
        let r = check(&host(t.path()), false);
        assert_eq!(r.status, Status::Fail, "{r}");
        assert!(r.summary.contains("line 1 is malformed"), "{r}");
    }

    #[test]
    fn owner_is_checked_on_the_real_system() {
        let t = tempfile::tempdir().expect("tmp");
        seal(t.path(), &[("a", "1")]);
        // Test files belong to the test user, not root.
        let r = check(&host(t.path()), true);
        let is_root = std::fs::metadata(t.path()).map(|m| {
            use std::os::unix::fs::MetadataExt;
            m.uid() == 0
        });
        if is_root.ok() == Some(false) {
            assert_eq!(r.status, Status::Fail);
            assert!(r.summary.contains("not root"));
        }
    }
}
