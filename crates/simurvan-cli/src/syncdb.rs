//! pacman's synced databases, read directly (ADR 0362): each
//! `/var/lib/pacman/sync/REPO.db` is a tar archive, compressed as pacman
//! writes it (gzip, zstd, or none), with one `NAME-VERSION-RELEASE/desc`
//! entry per package. Reading them here, never `pacman -Si`, makes the
//! Install page's package index in tens of milliseconds and lets the
//! pacman hook make it after every transaction.
//!
//! Only what the index needs is read from a `desc`: `%NAME%`,
//! `%VERSION%`, `%DESC%`, `%CSIZE%`, `%ISIZE%` and `%DEPENDS%` (for the
//! graphical-app mark). An entry that is not a package's `desc` is
//! skipped; a database that does not read is an error for that database
//! alone, so one damaged repository never hides the others.
use crate::repo::{Pkg, graphical};
use std::io::Read as _;
use std::path::Path;

/// Where pacman keeps the synced databases.
pub const SYNC_DIR: &str = "var/lib/pacman/sync";

/// The archive inside `raw`: gzip and zstd are unpacked, a plain tar is
/// taken as it is. xz and bzip2, which `repo-add` can also write, are
/// refused by name.
///
/// # Errors
///
/// When the compression is unknown or does not unpack.
pub fn unpack(raw: &[u8]) -> Result<Vec<u8>, String> {
    let _ = raw;
    Err("not yet".into())
}

/// The regular files of a tar archive, by path, in the archive's order.
/// GNU long names (`L`) and pax headers (`x`, their `path`) name the
/// entry after them.
///
/// # Errors
///
/// When a header's size does not read or the archive ends inside an entry.
pub fn files(tar: &[u8]) -> Result<Vec<(String, &[u8])>, String> {
    let _ = tar;
    Err("not yet".into())
}

/// The package a `desc` describes, of repository `repo`; `None` without a
/// `%NAME%`.
pub fn parse_desc(repo: &str, text: &str) -> Option<Pkg> {
    let _ = (repo, text);
    None
}

/// Every package of the database `raw` (the file's bytes), in its order.
///
/// # Errors
///
/// When it does not unpack or read as a tar archive.
pub fn read_db(repo: &str, raw: &[u8]) -> Result<Vec<Pkg>, String> {
    let _ = (repo, raw);
    Err("not yet".into())
}

/// The repositories `pacman.conf` under `root` turns on, in its order.
pub fn repos(root: &Path) -> Vec<String> {
    let _ = root;
    Vec::new()
}

/// Every package of the repositories pacman.conf turns on, in pacman's
/// order (repositories as the file lists them, each database's own order
/// within), and a sentence for each database that could not be read.
pub fn read_all(root: &Path) -> (Vec<Pkg>, Vec<String>) {
    let _ = root;
    (Vec::new(), Vec::new())
}

#[cfg(test)]
pub mod tests {
    #![allow(clippy::expect_used, clippy::unwrap_used)]
    use super::*;
    use std::io::Write as _;

    /// A ustar header for `name`, `size` bytes, of `kind` ('0', '5', 'L', 'x').
    fn header(name: &str, size: usize, kind: u8) -> [u8; 512] {
        let mut h = [0u8; 512];
        let n = name.as_bytes();
        h[..n.len().min(100)].copy_from_slice(&n[..n.len().min(100)]);
        h[100..107].copy_from_slice(b"0000644");
        h[108..115].copy_from_slice(b"0000000");
        h[116..123].copy_from_slice(b"0000000");
        let s = format!("{size:011o}");
        h[124..135].copy_from_slice(s.as_bytes());
        h[136..147].copy_from_slice(b"00000000000");
        h[156] = kind;
        h[257..263].copy_from_slice(b"ustar\0");
        h[263..265].copy_from_slice(b"00");
        h[148..156].copy_from_slice(b"        ");
        let sum: u32 = h.iter().map(|b| u32::from(*b)).sum();
        let c = format!("{sum:06o}\0 ");
        h[148..156].copy_from_slice(c.as_bytes());
        h
    }

    fn push(out: &mut Vec<u8>, name: &str, data: &[u8], kind: u8) {
        out.extend_from_slice(&header(name, data.len(), kind));
        out.extend_from_slice(data);
        let pad = (512 - data.len() % 512) % 512;
        out.extend(std::iter::repeat_n(0u8, pad));
    }

    /// A tar of `entries` (path, text); a path ending in `/` is a folder.
    pub fn tar(entries: &[(&str, &str)]) -> Vec<u8> {
        let mut out = Vec::new();
        for (name, text) in entries {
            if name.ends_with('/') {
                push(&mut out, name, b"", b'5');
            } else if name.len() > 100 {
                // A GNU long name, as bsdtar writes one.
                let mut long = name.as_bytes().to_vec();
                long.push(0);
                push(&mut out, "././@LongLink", &long, b'L');
                push(&mut out, &name[..100], text.as_bytes(), b'0');
            } else {
                push(&mut out, name, text.as_bytes(), b'0');
            }
        }
        out.extend(std::iter::repeat_n(0u8, 1024));
        out
    }

    pub fn gz(b: &[u8]) -> Vec<u8> {
        let mut e = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
        e.write_all(b).unwrap();
        e.finish().unwrap()
    }

    fn zst(b: &[u8]) -> Vec<u8> {
        ruzstd::encoding::compress_to_vec(b, ruzstd::encoding::CompressionLevel::Fastest)
    }

    /// A package's `desc`, as repo-add writes it.
    pub fn desc(name: &str, ver: &str, about: &str, depends: &[&str]) -> String {
        let mut t = format!(
            "%FILENAME%\n{name}-{ver}-x86_64.pkg.tar.zst\n\n%NAME%\n{name}\n\n%BASE%\n{name}\n\n\
             %VERSION%\n{ver}\n\n%DESC%\n{about}\n\n%CSIZE%\n2048\n\n%ISIZE%\n10240\n\n\
             %SHA256SUM%\n00\n\n%LICENSE%\nGPL\n\n%ARCH%\nx86_64\n\n"
        );
        if !depends.is_empty() {
            t.push_str("%DEPENDS%\n");
            for d in depends {
                t.push_str(d);
                t.push('\n');
            }
            t.push('\n');
        }
        t
    }

    /// A sync database of `pkgs` (name, version, description, depends).
    pub fn db(pkgs: &[(&str, &str, &str, &[&str])]) -> Vec<u8> {
        let mut owned: Vec<(String, String)> = Vec::new();
        for (n, v, a, d) in pkgs {
            owned.push((format!("{n}-{v}/"), String::new()));
            owned.push((format!("{n}-{v}/desc"), desc(n, v, a, d)));
        }
        let refs: Vec<(&str, &str)> = owned
            .iter()
            .map(|(a, b)| (a.as_str(), b.as_str()))
            .collect();
        gz(&tar(&refs))
    }

    #[test]
    fn a_desc_is_read_for_what_the_index_needs() {
        let p = parse_desc("extra", &desc("firefox", "134.0-1", "Fast, Private & Safe Web Browser", &["gtk3", "nss>=3.0"])).unwrap();
        assert_eq!(p.repo, "extra");
        assert_eq!(p.name, "firefox");
        assert_eq!(p.version, "134.0-1");
        assert_eq!(p.about, "Fast, Private & Safe Web Browser");
        assert_eq!(p.download, 2048);
        assert_eq!(p.size, 10240);
        assert!(p.app, "gtk3 makes it a graphical app");
        let lib = parse_desc("core", &desc("readline", "8.2-1", "GNU readline library", &["glibc"])).unwrap();
        assert!(!lib.app);
        // A desc with no name is no package.
        assert_eq!(parse_desc("core", "%VERSION%\n1-1\n\n"), None);
        // A description of several lines is one line.
        let two = parse_desc("core", "%NAME%\nx\n\n%DESC%\nfirst\nsecond\n\n").unwrap();
        assert_eq!(two.about, "first second");
    }

    #[test]
    fn a_database_reads_gzip_zstd_and_plain_tar() {
        let t = tar(&[
            ("bash-5.2-1/", ""),
            ("bash-5.2-1/desc", &desc("bash", "5.2-1", "The GNU Bourne Again shell", &["glibc"])),
            ("gimp-3.0-1/", ""),
            ("gimp-3.0-1/desc", &desc("gimp", "3.0-1", "GNU Image Manipulation Program", &["gtk3"])),
            ("gimp-3.0-1/files", "%FILES%\nusr/bin/gimp\n"),
        ]);
        for raw in [gz(&t), zst(&t), t.clone()] {
            let pkgs = read_db("extra", &raw).unwrap();
            let names: Vec<&str> = pkgs.iter().map(|p| p.name.as_str()).collect();
            assert_eq!(names, ["bash", "gimp"]);
            assert!(pkgs[1].app);
        }
        // xz is said by name, garbage as not a database.
        let xz = [0xfd, b'7', b'z', b'X', b'Z', 0, 0, 0];
        assert!(unpack(&xz).unwrap_err().contains("xz"));
        assert!(read_db("extra", b"a").is_err());
        // An archive cut inside an entry is an error, never a short list.
        let cut = &t[..512 + 100];
        assert!(files(cut).is_err());
    }

    #[test]
    fn long_names_and_pax_paths_name_the_entry_after_them() {
        let long = format!("{}-1.0-1/desc", "a".repeat(120));
        let t = tar(&[(&long, &desc(&"a".repeat(120), "1.0-1", "long", &[]))]);
        let f = files(&t).unwrap();
        assert_eq!(f.len(), 1);
        assert_eq!(f[0].0, long);
        let mut pax = Vec::new();
        let rec = "30 path=pkg-name-9.9-1/desc\n";
        push(&mut pax, "PaxHeader/x", rec.as_bytes(), b'x');
        push(&mut pax, "ignored", desc("pkg-name", "9.9-1", "pax", &[]).as_bytes(), b'0');
        pax.extend(std::iter::repeat_n(0u8, 1024));
        let f = files(&pax).unwrap();
        assert_eq!(f[0].0, "pkg-name-9.9-1/desc");
        let pkgs = read_db("x", &pax).unwrap();
        assert_eq!(pkgs[0].name, "pkg-name");
    }

    #[test]
    fn the_repositories_are_read_in_pacman_confs_order_and_only_those_on() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let sync = root.join(SYNC_DIR);
        std::fs::create_dir_all(&sync).unwrap();
        std::fs::create_dir_all(root.join("etc")).unwrap();
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\nArchitecture = auto\n\n[simurvan]\nServer = x\n[core]\nInclude = /etc/pacman.d/mirrorlist\n#[multilib]\n[extra]\n",
        )
        .unwrap();
        std::fs::write(sync.join("core.db"), db(&[("bash", "5.2-1", "shell", &[])])).unwrap();
        std::fs::write(sync.join("extra.db"), db(&[("bash", "5.3-1", "newer", &[]), ("gimp", "3-1", "img", &["gtk3"])])).unwrap();
        // Turned off in pacman.conf: its database stays, never read.
        std::fs::write(sync.join("multilib.db"), db(&[("lib32-glibc", "2-1", "32", &[])])).unwrap();
        // On, but damaged: said, the others still read.
        std::fs::write(sync.join("simurvan.db"), b"not a database").unwrap();
        assert_eq!(repos(root), ["simurvan", "core", "extra"]);
        let (pkgs, bad) = read_all(root);
        let got: Vec<String> = pkgs.iter().map(|p| format!("{}/{}", p.repo, p.name)).collect();
        assert_eq!(got, ["core/bash", "extra/bash", "extra/gimp"]);
        assert_eq!(bad.len(), 1);
        assert!(bad[0].contains("simurvan.db"), "{bad:?}");
    }
}
