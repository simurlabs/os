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
use std::io::Read;
use std::path::Path;

/// Where pacman keeps the synced databases.
pub const SYNC_DIR: &str = "var/lib/pacman/sync";

/// The most a database may unpack to: Arch's biggest (extra) is tens of
/// MB unpacked, so this leaves room while a crafted frame cannot take the
/// machine's memory.
pub const MAX_UNPACKED: u64 = 1 << 30;

/// The archive inside `raw`: gzip and zstd are unpacked, a plain tar is
/// taken as it is. xz and bzip2, which `repo-add` can also write, are
/// refused by name.
///
/// # Errors
///
/// When the compression is unknown, does not unpack, or unpacks past
/// [`MAX_UNPACKED`].
pub fn unpack(raw: &[u8]) -> Result<Vec<u8>, String> {
    unpack_bounded(raw, MAX_UNPACKED)
}

/// [`unpack`] with at most `max` bytes unpacked: past it, an error, the
/// rest never read.
///
/// # Errors
///
/// As [`unpack`].
pub fn unpack_bounded(raw: &[u8], max: u64) -> Result<Vec<u8>, String> {
    fn bounded(r: impl Read, max: u64, what: &str) -> Result<Vec<u8>, String> {
        let mut out = Vec::new();
        r.take(max.saturating_add(1))
            .read_to_end(&mut out)
            .map_err(|e| format!("{what}: {e}"))?;
        if out.len() as u64 > max {
            return Err(format!("{what}: unpacks bigger than {max} bytes"));
        }
        Ok(out)
    }
    match raw {
        [0x1f, 0x8b, ..] => bounded(flate2::read::MultiGzDecoder::new(raw), max, "gzip"),
        [0x28, 0xb5, 0x2f, 0xfd, ..] => {
            let d =
                ruzstd::decoding::StreamingDecoder::new(raw).map_err(|e| format!("zstd: {e}"))?;
            bounded(d, max, "zstd")
        }
        [0xfd, b'7', b'z', b'X', b'Z', 0, ..] => {
            Err("compressed with xz, which this reader does not take".into())
        }
        [b'B', b'Z', b'h', ..] => {
            Err("compressed with bzip2, which this reader does not take".into())
        }
        _ if raw.len() >= 512 && raw.get(257..262) == Some(b"ustar".as_slice()) => {
            if raw.len() as u64 > max {
                return Err(format!("tar: bigger than {max} bytes"));
            }
            Ok(raw.to_vec())
        }
        _ => Err("not a pacman database (no known compression, no tar)".into()),
    }
}

/// A header field: the text up to its first NUL.
fn field(h: &[u8]) -> &[u8] {
    h.iter().position(|b| *b == 0).map_or(h, |n| &h[..n])
}

/// An octal number field (spaces and NULs around it allowed).
fn octal(h: &[u8]) -> Option<usize> {
    let t = std::str::from_utf8(field(h)).ok()?.trim();
    if t.is_empty() {
        return Some(0);
    }
    usize::from_str_radix(t, 8).ok()
}

/// A pax header's `path` record (`LEN path=VALUE\n` records).
fn pax_path(data: &[u8]) -> Option<String> {
    let text = std::str::from_utf8(data).ok()?;
    text.lines()
        .filter_map(|l| l.split_once(' ').map(|(_, kv)| kv))
        .find_map(|kv| kv.strip_prefix("path=").map(str::to_owned))
}

pub fn files(tar: &[u8]) -> Result<Vec<(String, &[u8])>, String> {
    let mut out = Vec::new();
    let mut at = 0usize;
    let mut next_name: Option<String> = None;
    let mut ended = false;
    while at + 512 <= tar.len() {
        let h = &tar[at..at + 512];
        if h.iter().all(|b| *b == 0) {
            ended = true;
            break;
        }
        let size =
            octal(&h[124..136]).ok_or_else(|| format!("a header at byte {at} has no size"))?;
        let start = at + 512;
        let end = start
            .checked_add(size)
            .filter(|e| *e <= tar.len())
            .ok_or_else(|| format!("the archive ends inside an entry at byte {at}"))?;
        let data = &tar[start..end];
        let kind = h[156];
        match kind {
            b'L' => next_name = Some(String::from_utf8_lossy(field(data)).into_owned()),
            b'x' => next_name = pax_path(data).or(next_name),
            b'g' => {}
            b'0' | 0 => {
                let name = next_name.take().unwrap_or_else(|| {
                    let base = String::from_utf8_lossy(field(&h[..100])).into_owned();
                    let prefix = field(&h[345..500]);
                    if h.get(257..262) == Some(b"ustar".as_slice()) && !prefix.is_empty() {
                        format!("{}/{base}", String::from_utf8_lossy(prefix))
                    } else {
                        base
                    }
                });
                out.push((name, data));
            }
            _ => next_name = None,
        }
        at = start + size.div_ceil(512) * 512;
    }
    // Bytes left that are not a whole header: cut inside one.
    if at > tar.len() || (!ended && at < tar.len()) {
        return Err("the archive ends inside an entry".into());
    }
    Ok(out)
}

pub fn parse_desc(repo: &str, text: &str) -> Option<Pkg> {
    let mut p = Pkg {
        repo: repo.to_owned(),
        ..Pkg::default()
    };
    let mut depends: Vec<&str> = Vec::new();
    let mut key = "";
    for l in text.lines() {
        let l = l.trim_end();
        if l.is_empty() {
            key = "";
            continue;
        }
        if l.len() > 2 && l.starts_with('%') && l.ends_with('%') && key.is_empty() {
            key = l;
            continue;
        }
        match key {
            "%NAME%" => l.clone_into(&mut p.name),
            "%VERSION%" => l.clone_into(&mut p.version),
            "%DESC%" if p.about.is_empty() => l.clone_into(&mut p.about),
            "%DESC%" => {
                p.about.push(' ');
                p.about.push_str(l);
            }
            "%CSIZE%" => p.download = l.parse().unwrap_or(0),
            "%ISIZE%" => p.size = l.parse().unwrap_or(0),
            "%DEPENDS%" => depends.push(l),
            _ => {}
        }
    }
    if p.name.is_empty() {
        return None;
    }
    p.app = graphical(&p.name, &depends);
    Some(p)
}

pub fn read_db(repo: &str, raw: &[u8]) -> Result<Vec<Pkg>, String> {
    let tar = unpack(raw)?;
    let mut out = Vec::new();
    for (name, data) in files(&tar)? {
        if name
            .rsplit_once('/')
            .is_some_and(|(dir, f)| f == "desc" && !dir.contains('/'))
            && let Some(p) = parse_desc(repo, &String::from_utf8_lossy(data))
        {
            out.push(p);
        }
    }
    Ok(out)
}

/// The repositories pacman.conf turns on, in pacman's order: its own
/// sections and those the files it includes declare, each read where
/// its `Include =` stands.
pub fn repos(root: &Path) -> Vec<String> {
    conf_walk(root).0
}

/// pacman.conf read as pacman reads it: the repositories it turns on,
/// in order, and every file read on the way (pacman.conf first, then
/// each included file where its `Include =` stands). A file including
/// itself is not read again, and the depth stops at pacman's ten.
pub fn conf_walk(root: &Path) -> (Vec<String>, Vec<std::path::PathBuf>) {
    let mut repos: Vec<String> = Vec::new();
    let mut read: Vec<std::path::PathBuf> = Vec::new();
    let mut open: Vec<std::path::PathBuf> = Vec::new();
    let conf = root.join("etc/pacman.conf");
    walk(root, &conf, &mut open, &mut repos, &mut read);
    (repos, read)
}

fn walk(
    root: &Path,
    file: &Path,
    open: &mut Vec<std::path::PathBuf>,
    repos: &mut Vec<String>,
    read: &mut Vec<std::path::PathBuf>,
) {
    if open.len() >= 10 || open.iter().any(|f| f == file) {
        return;
    }
    read.push(file.to_path_buf());
    let Ok(text) = std::fs::read_to_string(file) else {
        return;
    };
    open.push(file.to_path_buf());
    for l in text.lines() {
        let l = l.trim();
        if let Some(r) = l.strip_prefix('[').and_then(|r| r.strip_suffix(']')) {
            if r != "options" && !repos.iter().any(|x| x == r) {
                repos.push(r.to_owned());
            }
        } else if let Some(v) = l.strip_prefix("Include")
            && let Some(path) = v.trim_start().strip_prefix('=')
        {
            for f in crate::repo::included(root, path.trim()) {
                walk(root, &f, open, repos, read);
            }
        }
    }
    open.pop();
}

pub fn read_all(root: &Path) -> (Vec<Pkg>, Vec<String>) {
    let mut pkgs = Vec::new();
    let mut bad = Vec::new();
    for r in repos(root) {
        let path = root.join(SYNC_DIR).join(format!("{r}.db"));
        let raw = match std::fs::read(&path) {
            Ok(b) => b,
            // On, but never synced yet: nothing of it to show.
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => continue,
            Err(e) => {
                bad.push(format!("{r}.db: {e}"));
                continue;
            }
        };
        match read_db(&r, &raw) {
            Ok(mut p) => pkgs.append(&mut p),
            Err(e) => bad.push(format!("{r}.db: {e}")),
        }
    }
    (pkgs, bad)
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
        let p = parse_desc(
            "extra",
            &desc(
                "firefox",
                "134.0-1",
                "Fast, Private & Safe Web Browser",
                &["gtk3", "nss>=3.0"],
            ),
        )
        .unwrap();
        assert_eq!(p.repo, "extra");
        assert_eq!(p.name, "firefox");
        assert_eq!(p.version, "134.0-1");
        assert_eq!(p.about, "Fast, Private & Safe Web Browser");
        assert_eq!(p.download, 2048);
        assert_eq!(p.size, 10240);
        assert!(p.app, "gtk3 makes it a graphical app");
        let lib = parse_desc(
            "core",
            &desc("readline", "8.2-1", "GNU readline library", &["glibc"]),
        )
        .unwrap();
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
            (
                "bash-5.2-1/desc",
                &desc("bash", "5.2-1", "The GNU Bourne Again shell", &["glibc"]),
            ),
            ("gimp-3.0-1/", ""),
            (
                "gimp-3.0-1/desc",
                &desc("gimp", "3.0-1", "GNU Image Manipulation Program", &["gtk3"]),
            ),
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
        push(
            &mut pax,
            "ignored",
            desc("pkg-name", "9.9-1", "pax", &[]).as_bytes(),
            b'0',
        );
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
        std::fs::write(
            sync.join("extra.db"),
            db(&[
                ("bash", "5.3-1", "newer", &[]),
                ("gimp", "3-1", "img", &["gtk3"]),
            ]),
        )
        .unwrap();
        // Turned off in pacman.conf: its database stays, never read.
        std::fs::write(
            sync.join("multilib.db"),
            db(&[("lib32-glibc", "2-1", "32", &[])]),
        )
        .unwrap();
        // On, but damaged: said, the others still read.
        std::fs::write(sync.join("simurvan.db"), b"not a database").unwrap();
        assert_eq!(repos(root), ["simurvan", "core", "extra"]);
        let (pkgs, bad) = read_all(root);
        let got: Vec<String> = pkgs
            .iter()
            .map(|p| format!("{}/{}", p.repo, p.name))
            .collect();
        assert_eq!(got, ["core/bash", "extra/bash", "extra/gimp"]);
        assert_eq!(bad.len(), 1);
        assert!(bad[0].contains("simurvan.db"), "{bad:?}");
    }

    #[test]
    fn include_paths_are_globbed_as_pacman_globs_them() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        for d in ["etc/pacman.d/a1", "etc/pacman.d/b2", "etc/pacman.d/zz"] {
            std::fs::create_dir_all(root.join(d)).unwrap();
        }
        for (f, r) in [
            ("etc/pacman.d/a1/x.conf", "ax"),
            ("etc/pacman.d/b2/x.conf", "bx"),
            ("etc/pacman.d/zz/x.conf", "zx"),
            ("etc/pacman.d/b2/y.conf", "by"),
            ("etc/pacman.d/b2/.h.conf", "hidden"),
        ] {
            std::fs::write(root.join(f), format!("[{r}]\n")).unwrap();
        }
        // `?`, a class with a range, a negated class and `*` in a folder's
        // place; dot files only for a pattern that starts with a dot; a
        // pattern that matches nothing reads nothing.
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\nInclude = /etc/pacman.d/?[0-9]/x.conf\nInclude = /etc/pacman.d/[!ab]*/x.conf\nInclude = /etc/pacman.d/*/[xy].co?f\nInclude = /etc/pacman.d/*/*.none\n",
        )
        .unwrap();
        assert_eq!(repos(root), ["ax", "bx", "zx", "by"]);
    }

    #[test]
    fn an_archive_that_unpacks_past_the_bound_is_refused_not_read_whole() {
        // A database that would unpack bigger than the bound is said, never
        // read into memory whole (a crafted frame cannot exhaust it).
        let big = vec![0_u8; 3 << 20];
        for raw in [gz(&big), zst(&big)] {
            let e = unpack_bounded(&raw, 1 << 20).unwrap_err();
            assert!(e.contains("bigger than"), "{e}");
            assert_eq!(unpack_bounded(&raw, 4 << 20).unwrap().len(), big.len());
        }
        const { assert!(MAX_UNPACKED >= 1 << 30, "real databases fit") };
    }

    #[test]
    fn repositories_declared_in_included_files_are_read_in_place() {
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        let sync = root.join(SYNC_DIR);
        std::fs::create_dir_all(&sync).unwrap();
        std::fs::create_dir_all(root.join("etc/pacman.d/repos.d")).unwrap();
        // core's mirrors, then a folder of repositories, then extra; one
        // file includes itself, which pacman stops and so do we.
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\nInclude = /etc/pacman.d/top\n[core]\nInclude = /etc/pacman.d/mirrorlist\nInclude = /etc/pacman.d/repos.d/*.conf\n#Include = /etc/pacman.d/off\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n",
        )
        .unwrap();
        std::fs::write(root.join("etc/pacman.d/top"), "[first]\nServer = t\n").unwrap();
        std::fs::write(root.join("etc/pacman.d/mirrorlist"), "Server = x\n").unwrap();
        std::fs::write(root.join("etc/pacman.d/off"), "[never]\n").unwrap();
        std::fs::write(
            root.join("etc/pacman.d/repos.d/20-b.conf"),
            "[bee]\nServer = b\nInclude = /etc/pacman.d/repos.d/20-b.conf\n",
        )
        .unwrap();
        std::fs::write(
            root.join("etc/pacman.d/repos.d/10-a.conf"),
            "#[gone]\n[ay]\nServer = a\n[extra]\n",
        )
        .unwrap();
        assert_eq!(repos(root), ["first", "core", "ay", "extra", "bee"]);
        std::fs::write(sync.join("ay.db"), db(&[("tool", "1-1", "a tool", &[])])).unwrap();
        let (pkgs, bad) = read_all(root);
        let got: Vec<String> = pkgs
            .iter()
            .map(|p| format!("{}/{}", p.repo, p.name))
            .collect();
        assert_eq!(got, ["ay/tool"]);
        assert!(bad.is_empty(), "{bad:?}");
    }

    /// The time to read real sync databases and write the index and the
    /// list: `SIMURVAN_BENCH_DBS=DIR` with core.db, extra.db, multilib.db
    /// (an Arch mirror's), run with `--ignored --nocapture`.
    #[test]
    #[ignore = "needs real sync databases"]
    #[allow(clippy::print_stdout)]
    fn bench_real_databases() {
        let Some(dir) = std::env::var_os("SIMURVAN_BENCH_DBS") else {
            return;
        };
        let tmp = tempfile::tempdir().unwrap();
        let root = tmp.path();
        std::fs::create_dir_all(root.join(SYNC_DIR)).unwrap();
        std::fs::create_dir_all(root.join("etc")).unwrap();
        std::fs::write(
            root.join("etc/pacman.conf"),
            "[options]\n[core]\n[extra]\n[multilib]\n",
        )
        .unwrap();
        for r in ["core", "extra", "multilib"] {
            std::fs::copy(
                std::path::Path::new(&dir).join(format!("{r}.db")),
                root.join(SYNC_DIR).join(format!("{r}.db")),
            )
            .unwrap();
        }
        let t = std::time::Instant::now();
        let (pkgs, bad) = read_all(root);
        let read = t.elapsed();
        assert!(bad.is_empty(), "{bad:?}");
        let (i, l) = (root.join("i.tsv"), root.join("p.list"));
        let t = std::time::Instant::now();
        crate::repo::make(root, &i, &l).unwrap();
        let both = t.elapsed();
        let t = std::time::Instant::now();
        crate::repo::make(root, &i, &l).unwrap();
        let kept = t.elapsed();
        let list = std::fs::read_to_string(&l).unwrap();
        println!(
            "BENCH packages={} read_all={:?} make(both)={:?} make(kept)={:?} list_rows={} list_bytes={} index_bytes={}",
            pkgs.len(),
            read,
            both,
            kept,
            list.lines().count() - 1,
            list.len(),
            std::fs::metadata(&i).unwrap().len()
        );
    }
}
