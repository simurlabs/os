//! The admin's part of Limine's menu (ADR 0131): options and entries of
//! their own, kept apart from Simurvan's, so an edit to the boot menu never
//! stops an update and an update never undoes the edit.
//!
//! Limine has no include directive, so the admin's part lives in drop-in
//! files, [`DROP_IN`]`/*.conf` in Limine's own syntax, and
//! [`crate::limine::write_config`] writes them into [`crate::limine::CONFIG`]
//! around Simurvan's lines, as grub-mkconfig writes `/etc/grub.d`. `/etc` is
//! in the snapshot pair, so the admin's part rolls back with the system it
//! belongs to; the EFI partition is in no snapshot.
//!
//! [`CONFIG`](crate::limine::CONFIG) itself may still be edited by hand.
//! Simurvan keeps the hash of the text it last wrote ([`RENDERED`]); a config
//! that no longer matches it was edited, and the next write first moves the
//! edit into [`ADOPTED`] (a three-way keep, as ucf does with its
//! hash file), so nothing typed there is lost.
//! `simurvan boot reset <option>` ([`reset`]) gives an option back to
//! Simurvan.

use crate::limine::{self, Admin, Config, option_of, split_lines};
use crate::{Error, Exec, Machine, io_err};
use std::path::Path;

/// The admin's drop-in directory: every `*.conf` in it, in name order.
pub const DROP_IN: &str = "/etc/simurvan/boot/limine.d";
/// The one drop-in Simurvan writes: what was edited in
/// [`limine::CONFIG`] by hand and is not in the admin's own files. Named
/// to come last, so the newest edit of an option wins.
pub const ADOPTED: &str = "90-edited-in-limine-conf.conf";
/// On the EFI partition: the hash of the config Simurvan last wrote. On
/// the same partition as the config and, like it, in no snapshot, so a
/// rollback never pairs one with the other's past.
pub const RENDERED: &str = "simurvan/limine-conf.written";
/// The macros Limine defines itself.
const BUILT_IN_MACROS: [&str; 3] = ["ARCH", "FW_TYPE", "LOADER_ARCH"];

/// FNV-1a over `text`: tells Simurvan's last write from a hand edit
/// (integrity, not security: the EFI partition has no secrets to keep).
#[must_use]
pub fn text_hash(text: &str) -> String {
    let mut h: u64 = 0xcbf2_9ce4_8422_2325;
    for &b in text.as_bytes() {
        h ^= u64::from(b);
        h = h.wrapping_mul(0x0100_0000_01b3);
    }
    format!("{h:016x}")
}

/// The drop-in files, by name, with their text, in the order they apply.
fn drop_ins<E: Exec>(m: &Machine<E>) -> Result<Vec<(String, String)>, Error> {
    let dir = m.path(DROP_IN);
    let read = match std::fs::read_dir(&dir) {
        Ok(r) => r,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(io_err(&dir)(e)),
    };
    let mut names: Vec<String> = read
        .filter_map(Result::ok)
        .map(|e| e.file_name().to_string_lossy().into_owned())
        .filter(|n| {
            !n.starts_with('.')
                && std::path::Path::new(n)
                    .extension()
                    .is_some_and(|e| e.eq_ignore_ascii_case("conf"))
        })
        .collect();
    names.sort();
    names
        .into_iter()
        .map(|n| {
            let p = dir.join(&n);
            let text = std::fs::read_to_string(&p).map_err(|e| {
                Error::Invalid(format!(
                    "{}: {e}; a drop-in must be UTF-8 text in Limine's syntax",
                    p.display()
                ))
            })?;
            Ok((n, text))
        })
        .collect()
}

/// The drop-ins as one admin part: for each option, the lines of the last
/// file that sets it (a later file overrides an earlier one, as in
/// `/etc/default/grub.d`); comments, macros and entries of every file.
fn merge(parts: &[(String, Admin)]) -> Admin {
    let mut out = Admin::default();
    for (i, (_, a)) in parts.iter().enumerate() {
        for l in &a.globals {
            let later =
                option_of(l).is_some_and(|(k, _)| parts[i + 1..].iter().any(|(_, b)| b.owns(&k)));
            if !later {
                out.globals.push(l.clone());
            }
        }
        out.entries.extend(a.entries.iter().cloned());
    }
    out.normalized().0
}

/// The admin's part as the drop-ins have it, without looking at the
/// config on the EFI partition.
///
/// # Errors
///
/// Fails when a drop-in cannot be read or sets what no one but Simurvan
/// may ([`limine::refused_option`]), naming the file and line.
pub fn from_drop_ins<E: Exec>(m: &Machine<E>) -> Result<Admin, Error> {
    let dir = m.path(DROP_IN);
    let parts = drop_ins(m)?
        .into_iter()
        .map(|(n, text)| {
            let name = dir.join(&n).display().to_string();
            Admin::from_drop_in(&text, &name).map(|a| (n, a))
        })
        .collect::<Result<Vec<_>, _>>()?;
    Ok(merge(&parts))
}

/// Whether the config on the EFI partition was changed since Simurvan
/// wrote it: its text against [`RENDERED`]. A config from before ADR 0131
/// has no hash: it counts as edited unless it is exactly what Simurvan
/// would write for it, so whatever an admin added to it is kept.
fn edited<E: Exec>(m: &Machine<E>, live: &str) -> bool {
    let esp = m.path(limine::ESP);
    match std::fs::read_to_string(esp.join(RENDERED)) {
        Ok(h) => h.trim() != text_hash(live),
        Err(_) => Config::parse(live).map(|c| c.render()).ok().as_deref() != Some(live),
    }
}

/// Record `text` as what Simurvan wrote to the config ([`RENDERED`]).
///
/// # Errors
///
/// Fails when the record cannot be written.
pub(crate) fn record_written<E: Exec>(m: &Machine<E>, text: &str) -> Result<(), Error> {
    let p = m.path(limine::ESP).join(RENDERED);
    if let Some(d) = p.parent() {
        std::fs::create_dir_all(d).map_err(io_err(d))?;
    }
    crate::write_atomic(&p, format!("{}\n", text_hash(text)).as_bytes())
}

/// Entries as blocks, each from its title line to the next title.
fn blocks(lines: &[String]) -> Vec<Vec<String>> {
    let mut out: Vec<Vec<String>> = Vec::new();
    for l in lines {
        if l.trim_start().starts_with('/') || out.is_empty() {
            out.push(Vec::new());
        }
        if let Some(b) = out.last_mut() {
            b.push(l.clone());
        }
    }
    out
}

/// `from` without one copy of each line of `taken`, compared without the
/// spaces around them.
fn without(from: &[String], taken: &[String]) -> Vec<String> {
    let mut left: Vec<&String> = taken.iter().collect();
    from.iter()
        .filter(|l| match left.iter().position(|t| t.trim() == l.trim()) {
            Some(i) => {
                left.remove(i);
                false
            }
            None => true,
        })
        .cloned()
        .collect()
}

/// Keep the admin's part of a hand-edited config `live` in [`ADOPTED`]:
/// what it holds and the admin's own drop-ins do not. Returns what changed,
/// in words for the admin. Nothing is written when nothing changed.
fn adopt<E: Exec>(m: &Machine<E>, live: &Config) -> Result<Vec<String>, Error> {
    let dir = m.path(DROP_IN);
    let files = drop_ins(m)?;
    let own: Vec<(String, Admin)> = files
        .iter()
        .filter(|(n, _)| n != ADOPTED)
        .map(|(n, t)| {
            Admin::from_drop_in(t, &dir.join(n).display().to_string()).map(|a| (n.clone(), a))
        })
        .collect::<Result<_, _>>()?;
    let mine = merge(&own);
    let (now, mut said) = live.admin.normalized();
    let globals = without(&now.globals, &mine.globals);
    let theirs = blocks(&mine.entries);
    let mut entries: Vec<String> = Vec::new();
    let mut left = theirs.clone();
    for b in blocks(&now.entries) {
        let same = |o: &Vec<String>| {
            o.len() == b.len() && o.iter().zip(&b).all(|(x, y)| x.trim() == y.trim())
        };
        match left.iter().position(same) {
            Some(i) => {
                left.remove(i);
            }
            None => entries.extend(b),
        }
    }
    for l in without(&mine.globals, &now.globals) {
        if option_of(&l).is_some() {
            said.push(format!(
                "`{}` is set in a file of yours in {DROP_IN}, so it stays; change it there",
                l.trim()
            ));
        }
    }
    let mut text = String::new();
    for l in globals.iter().chain(&entries) {
        text.push_str(l);
        text.push('\n');
    }
    let path = dir.join(ADOPTED);
    let before = files
        .iter()
        .find(|(n, _)| n == ADOPTED)
        .map(|(_, t)| t.clone());
    if before.as_deref().unwrap_or_default() == text {
        return Ok(said);
    }
    let had: Vec<String> = before
        .as_deref()
        .map(split_lines)
        .into_iter()
        .flatten()
        .map(str::to_owned)
        .collect();
    for l in without(&globals, &had) {
        if option_of(&l).is_some() {
            said.push(format!(
                "kept your edit `{}` in {}",
                l.trim(),
                path.display()
            ));
        }
    }
    for b in blocks(&without(&entries, &had)) {
        if let Some(t) = b.iter().find(|l| l.trim_start().starts_with('/')) {
            said.push(format!(
                "kept your menu entry `{}` in {}, after Simurvan's entries",
                t.trim().trim_start_matches('/'),
                path.display()
            ));
        }
    }
    if text.is_empty() {
        std::fs::remove_file(&path).map_err(io_err(&path))?;
    } else {
        std::fs::create_dir_all(&dir).map_err(io_err(&dir))?;
        crate::write_atomic(&path, text.as_bytes())?;
    }
    Ok(said)
}

/// The admin's part to write into the next config: a hand edit of the
/// config on the EFI partition first kept in [`ADOPTED`], then every
/// drop-in. Returns it with what was kept, in words.
///
/// # Errors
///
/// Fails when the config was edited by hand in a way Simurvan cannot read
/// (it is then left as it is: writing over it would lose the edit), or a
/// drop-in cannot be read or written.
pub fn current<E: Exec>(m: &Machine<E>) -> Result<(Admin, Vec<String>), Error> {
    current_for(m, &m.root)
}

/// [`current`] with the drop-ins of the root at `admin` instead of `m`'s.
/// A rollback renders the restored root's part while the replaced one
/// runs: the admin's part rolls back with the system it belongs to (ADR
/// 0131 d9; audit RX-SY-4). A hand edit of the config is still kept in
/// `m`'s drop-ins, the root it was made on.
///
/// # Errors
///
/// As [`current`], for the drop-ins at `admin`.
pub fn current_for<E: Exec>(m: &Machine<E>, admin: &Path) -> Result<(Admin, Vec<String>), Error> {
    let p = m.path(limine::ESP).join(limine::CONFIG);
    let said = match std::fs::read_to_string(&p) {
        Ok(live) if edited(m, &live) => {
            let parsed = Config::parse(&live).map_err(|e| {
                Error::Invalid(format!(
                    "{e}. {} was edited by hand and Simurvan keeps such edits, but cannot read this one; fix the line and run the command again",
                    p.display()
                ))
            })?;
            adopt(m, &parsed)?
        }
        _ => Vec::new(),
    };
    let owner = Machine {
        root: admin.to_owned(),
        exec: &m.exec,
        arch: m.arch,
    };
    Ok((from_drop_ins(&owner)?, said))
}

/// Keep a hand edit of the config now, and write the config again from
/// Simurvan's part and the drop-ins. Returns what was kept, in words;
/// nothing when the config was not edited.
///
/// # Errors
///
/// As [`current`] and [`limine::write_config`].
pub fn adopt_edits<E: Exec>(m: &Machine<E>) -> Result<Vec<String>, Error> {
    let p = m.path(limine::ESP).join(limine::CONFIG);
    let Ok(live) = std::fs::read_to_string(&p) else {
        return Ok(Vec::new());
    };
    if !edited(m, &live) {
        return Ok(Vec::new());
    }
    let (_, said) = current(m)?;
    limine::write_config(m, &limine::read_config(m)?)?;
    Ok(said)
}

/// `simurvan boot config`: the admin's hand edits kept ([`adopt_edits`],
/// each said through `kept`), then Limine's menu written again
/// ([`crate::limine::refresh_config`]). Under the update lock (audit
/// RX-SY-6): beside an update's converge, its write would be lost or taken
/// back by the update's undo.
///
/// # Errors
///
/// `Busy` while an update, a rollback or another boot change runs, or a
/// rollback waits for the restart; else as its two steps.
pub fn rewrite_menu<E: Exec>(
    m: &Machine<E>,
    scratch: &str,
    kept: &mut dyn FnMut(String),
) -> Result<crate::limine::Refresh, Error> {
    let _lock = crate::update::lock(m)?;
    crate::rollback::refuse_if_reboot_pending(m)?;
    for k in adopt_edits(m)? {
        kept(k);
    }
    crate::limine::refresh_config(m, scratch)
}

/// Give option `name` back to Simurvan (`simurvan boot reset <option>`):
/// its lines go out of every drop-in, and the config is written again, so
/// Simurvan's value (or Limine's default, for an option Simurvan does not
/// write) applies. Returns the files changed.
///
/// # Errors
///
/// Fails when no drop-in sets it, or a file cannot be written; a hand
/// edit of the config is kept first, as at every write.
pub fn reset<E: Exec>(m: &Machine<E>, name: &str) -> Result<Vec<String>, Error> {
    let key = option_of(&format!("{name}: x"))
        .map(|(k, _)| k)
        .filter(|k| !k.is_empty() && !k.contains(char::is_whitespace))
        .ok_or_else(|| Error::Invalid(format!("`{name}` is not an option name")))?;
    // Nothing else writes the EFI partition meanwhile (an update, a
    // rollback).
    let _lock = crate::update::lock(m)?;
    crate::rollback::refuse_if_reboot_pending(m)?;
    adopt_edits(m)?;
    let dir = m.path(DROP_IN);
    let mut changed = Vec::new();
    for (n, text) in drop_ins(m)? {
        let mut in_entries = false;
        let mut kept = String::new();
        let mut dropped = false;
        for l in split_lines(&text) {
            in_entries |= l.trim_start().starts_with('/');
            if !in_entries && option_of(l).is_some_and(|(k, _)| k == key) {
                dropped = true;
                continue;
            }
            kept.push_str(l);
            kept.push('\n');
        }
        if !dropped {
            continue;
        }
        let p = dir.join(&n);
        if n == ADOPTED && kept.trim().is_empty() {
            std::fs::remove_file(&p).map_err(io_err(&p))?;
        } else {
            crate::write_atomic(&p, kept.as_bytes())?;
        }
        changed.push(p.display().to_string());
    }
    if changed.is_empty() {
        return Err(Error::Invalid(format!(
            "no file in {DROP_IN} sets `{key}`: it is already Simurvan's (or Limine's default)"
        )));
    }
    if limine::configured(m) {
        limine::write_config(m, &limine::read_config(m)?)?;
    }
    Ok(changed)
}

/// The paths on the EFI partition a line of an entry names (`boot():/x`,
/// a hash suffix and a compressed mark left out).
fn boot_file(line: &str) -> Option<String> {
    let (k, v) = option_of(line)?;
    if !matches!(k.as_str(), "path" | "module_path" | "dtb_path") {
        return None;
    }
    let v = v.strip_prefix('$').unwrap_or(v);
    let p = v.strip_prefix("boot():/")?;
    Some(p.split('#').next().unwrap_or(p).to_owned())
}

/// What `simurvan doctor` says about the admin's part, each a sentence
/// with what to do: an edit not kept yet, a line Limine ignores, a macro
/// used but never defined (Limine makes it empty without a word), and an
/// entry of the admin's whose file is missing or is one of Simurvan's
/// slot copies, which every update replaces.
#[must_use]
pub fn problems<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let mut out = Vec::new();
    let esp = m.path(limine::ESP);
    let Ok(live) = std::fs::read_to_string(esp.join(limine::CONFIG)) else {
        return out;
    };
    if let Err(e) = from_drop_ins(m) {
        out.push(e.to_string());
    }
    let Ok(config) = Config::parse(&live) else {
        return out;
    };
    if edited(m, &live) {
        out.push(format!(
            "{} was edited by hand since Simurvan wrote it; the next change to the menu (or `sudo simurvan boot config`) keeps the edit in {DROP_IN}/{ADOPTED}",
            limine::CONFIG
        ));
    }
    out.extend(
        config
            .admin
            .normalized()
            .1
            .into_iter()
            .map(|s| format!("{s} at the next change to the menu")),
    );
    let mut seen: Vec<String> = Vec::new();
    for (k, _) in config.admin.globals.iter().filter_map(|l| option_of(l)) {
        if seen.contains(&k)
            && !limine::MULTI_VALUED.contains(&k.as_str())
            && !out
                .iter()
                .any(|o| o.contains(&format!("`{k}` is set twice")))
        {
            out.push(format!(
                "`{k}` is set twice in your boot options; Limine reads only the first, so remove the other from {DROP_IN}"
            ));
        }
        seen.push(k);
    }
    let defined: Vec<String> = split_lines(&live)
        .filter_map(|l| {
            l.trim()
                .strip_prefix("${")?
                .split_once("}=")
                .map(|(n, _)| n.to_owned())
        })
        .chain(BUILT_IN_MACROS.iter().map(|s| (*s).to_owned()))
        .collect();
    for l in split_lines(&live).filter(|l| !l.trim_start().starts_with("${")) {
        let mut rest = l;
        while let Some(i) = rest.find("${") {
            let after = &rest[i + 2..];
            let Some(j) = after.find('}') else { break };
            let name = &after[..j];
            if !defined.iter().any(|d| d == name)
                && !out.iter().any(|o| o.contains(&format!("${{{name}}}")))
            {
                out.push(format!(
                    "the macro ${{{name}}} is used but never defined, so Limine puts nothing in its place; define it (`${{{name}}}=...`) in {DROP_IN}"
                ));
            }
            rest = &after[j..];
        }
    }
    let mut title = String::new();
    for l in &config.admin.entries {
        if let Some(t) = l.trim().strip_prefix('/') {
            t.trim()
                .trim_start_matches(['/', '+'])
                .clone_into(&mut title);
            continue;
        }
        let Some(f) = boot_file(l) else { continue };
        if f.starts_with("simurvan/") {
            out.push(format!(
                "your menu entry `{title}` starts {f}, one of Simurvan's copies of an older kernel, which every update replaces; copy the files elsewhere on the EFI partition and point the entry there"
            ));
        } else if !esp.join(&f).is_file() {
            out.push(format!(
                "your menu entry `{title}` names {f}, which is not on the EFI partition, so it cannot boot; an update may have removed it (Simurvan's entries follow the installed kernel, yours do not)"
            ));
        }
    }
    out
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;
    use crate::fake::Script;
    use crate::limine::{Entry, Layout, Own};
    use std::path::Path;

    fn machine(t: &Path) -> Machine<Script> {
        for (n, body) in [("vmlinuz-linux", "K"), ("initramfs-linux.img", "I")] {
            assert!(std::fs::create_dir_all(t.join("boot/limine")).is_ok());
            assert!(std::fs::write(t.join("boot").join(n), body).is_ok());
        }
        Machine {
            root: t.to_owned(),
            exec: Script::default(),
            arch: crate::Arch::X86_64,
        }
    }

    /// Simurvan's part of a small config: the current kernel only.
    fn ours() -> Config {
        Config {
            timeout: 0,
            look: false,
            layout: Layout::Menu,
            entries: vec![Entry {
                own: Own::Current,
                kernel: "vmlinuz-linux".into(),
                modules: vec!["initramfs-linux.img".into()],
                cmdline: "root=UUID=x rw".into(),
                extra: Vec::new(),
            }],
            chains: Vec::new(),
            admin: Admin::default(),
        }
    }

    fn live(t: &Path) -> String {
        std::fs::read_to_string(t.join("boot/limine/limine.conf")).unwrap_or_default()
    }

    fn adopted(t: &Path) -> Option<String> {
        std::fs::read_to_string(t.join("etc/simurvan/boot/limine.d").join(ADOPTED)).ok()
    }

    fn drop_in(t: &Path, name: &str, text: &str) {
        let d = t.join("etc/simurvan/boot/limine.d");
        assert!(std::fs::create_dir_all(&d).is_ok());
        assert!(std::fs::write(d.join(name), text).is_ok());
    }

    const MINE: &str = "/my-lts\n    protocol: linux\n    path: boot():/vmlinuz-linux-lts#00ff\n    module_path: boot():/initramfs-linux-lts.img\n    cmdline: root=UUID=x rw # not a comment\n";

    #[test]
    fn a_hand_edit_of_the_config_is_kept_in_the_drop_in_and_by_every_later_write() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        for f in ["vmlinuz-linux-lts", "initramfs-linux-lts.img"] {
            assert!(std::fs::write(t.path().join("boot").join(f), "L").is_ok());
        }
        assert!(limine::write_config(&m, &ours()).is_ok());
        assert_eq!(adopted(t.path()), None, "nothing of the admin's yet");
        // By hand: a value below Simurvan's (Limine reads the first, so it
        // did nothing), an option of their own, and an entry of their own.
        let edited = live(t.path())
            .replace("timeout: 0\n", "timeout: 0\ntimeout: 10\nverbose: yes\n")
            + MINE;
        assert!(std::fs::write(t.path().join("boot/limine/limine.conf"), &edited).is_ok());
        assert!(problems(&m).iter().any(|p| p.contains("edited by hand")));
        // Any write keeps it: here a fact adding a kernel parameter.
        let mut next = limine::read_config(&m).expect("reads");
        next.entries[0].cmdline.push_str(" fbcon=nodefer");
        assert!(limine::write_config(&m, &next).is_ok());
        assert_eq!(
            adopted(t.path()).as_deref(),
            Some(format!("timeout: 10\nverbose: yes\n{MINE}").as_str())
        );
        let text = live(t.path());
        assert!(
            text.contains("\n# simurvan:admin-owned timeout; Simurvan's value: 0\ntimeout: 10\nverbose: yes\n# simurvan:begin\n"),
            "{text}"
        );
        assert_eq!(
            text.lines().filter(|l| l.starts_with("timeout:")).count(),
            1,
            "one line per option: {text}"
        );
        assert!(text.ends_with(&format!("# simurvan:end\n{MINE}")), "{text}");
        assert!(text.contains("cmdline: root=UUID=x rw fbcon=nodefer\n"));
        let back = limine::read_config(&m).expect("reads");
        assert_eq!(back.timeout, 0, "Simurvan's own value is kept beside");
        assert!(problems(&m).is_empty(), "{:?}", problems(&m));
        // Written again: the same file, and the drop-in as it was.
        assert!(limine::write_config(&m, &back).is_ok());
        assert_eq!(live(t.path()), text);
        assert_eq!(adopt_edits(&m).ok(), Some(Vec::new()));
    }

    #[test]
    fn a_line_the_admin_takes_out_of_the_drop_in_leaves_the_menu_at_the_next_write() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(
            t.path(),
            "10-mine.conf",
            "verbose: yes\nterm_font_scale: 2x2\n",
        );
        assert!(limine::write_config(&m, &ours()).is_ok());
        assert!(live(t.path()).contains("\nverbose: yes\n"));
        drop_in(t.path(), "10-mine.conf", "term_font_scale: 2x2\n");
        assert!(limine::write_config(&m, &limine::read_config(&m).expect("reads")).is_ok());
        let text = live(t.path());
        assert!(
            !text.contains("verbose"),
            "not taken back from the config: {text}"
        );
        assert!(text.contains("\nterm_font_scale: 2x2\n"));
        assert_eq!(adopted(t.path()), None);
    }

    #[test]
    fn a_later_drop_in_overrides_an_earlier_one_and_limine_sees_one_line() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(
            t.path(),
            "10-a.conf",
            "timeout: 3\n# my wallpaper\nwallpaper: boot():/a.png\n",
        );
        drop_in(t.path(), "20-b.conf", "timeout: 7\n");
        assert!(limine::write_config(&m, &ours()).is_ok());
        let text = live(t.path());
        assert!(text.contains("Simurvan's value: 0\ntimeout: 7\n"), "{text}");
        assert_eq!(
            text.lines().filter(|l| l.starts_with("timeout:")).count(),
            1,
            "{text}"
        );
        // Simurvan's look has no wallpaper here: the admin's is marked all
        // the same, so it reads back as theirs.
        assert!(text.contains("\n# simurvan:admin-owned wallpaper; Simurvan writes none\nwallpaper: boot():/a.png\n# my wallpaper\n"), "{text}");
    }

    #[test]
    fn a_drop_in_that_would_take_the_boot_default_is_refused_by_its_line() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(t.path(), "10-mine.conf", "verbose: yes\nDefault_Entry: 2\n");
        let got = limine::write_config(&m, &ours());
        assert!(
            matches!(&got, Err(Error::Invalid(e)) if e.contains("10-mine.conf line 2") && e.contains("default_entry")),
            "{got:?}"
        );
        assert!(!t.path().join("boot/limine/limine.conf").exists());
    }

    #[test]
    fn reset_gives_an_option_back_to_simurvan() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(t.path(), "10-mine.conf", "timeout: 4\nverbose: yes\n");
        // Each result is printed on failure: a flake here once showed only
        // the `matches!` text, with nothing on what the call returned.
        let wrote = limine::write_config(&m, &ours());
        assert!(wrote.is_ok(), "{wrote:?}");
        assert!(live(t.path()).contains("\ntimeout: 4\n"));
        // An edit made meanwhile in the config is kept, not lost to the reset.
        let edited = live(t.path()).replace("verbose: yes\n", "verbose: yes\nquiet: yes\n");
        let edit = std::fs::write(t.path().join("boot/limine/limine.conf"), &edited);
        assert!(edit.is_ok(), "{edit:?}");
        let got = reset(&m, "TIMEOUT");
        assert!(
            got.as_ref()
                .is_ok_and(|f| f.len() == 1 && f[0].ends_with("10-mine.conf")),
            "{got:?}"
        );
        let text = live(t.path());
        assert!(
            text.contains("\ntimeout: 0\n") && !text.contains("admin-owned"),
            "{text}"
        );
        assert!(text.contains("\nverbose: yes\nquiet: yes\n"), "{text}");
        assert_eq!(adopted(t.path()).as_deref(), Some("quiet: yes\n"));
        let again = reset(&m, "timeout");
        assert!(
            matches!(&again, Err(Error::Invalid(e)) if e.contains("already Simurvan's")),
            "{again:?}"
        );
        let unknown = reset(&m, "not an option");
        assert!(matches!(&unknown, Err(Error::Invalid(_))), "{unknown:?}");
    }

    /// Audit RX-SY-6: `boot config` is refused while an update holds the
    /// lock; it adopts nothing and writes no menu then.
    #[test]
    fn the_menu_is_not_rewritten_beside_a_running_update() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        let wrote = limine::write_config(&m, &ours());
        assert!(wrote.is_ok(), "{wrote:?}");
        let edited = live(t.path()).replace("timeout: 0\n", "timeout: 0\nquiet: yes\n");
        assert!(std::fs::write(t.path().join("boot/limine/limine.conf"), &edited).is_ok());
        let held = crate::update::lock(&m).expect("the lock is free");
        let mut said = Vec::new();
        let got = rewrite_menu(&m, "/run/s", &mut |k| said.push(k));
        assert!(
            matches!(&got, Err(Error::Busy(why)) if why.contains("another `simurvan update` is running")),
            "{got:?}"
        );
        assert!(said.is_empty(), "{said:?}");
        assert_eq!(live(t.path()), edited);
        assert_eq!(adopted(t.path()), None);
        drop(held);
    }

    /// Audit RX-SY-11, ADR 0100: `boot reset` writes no drop-in and no menu
    /// from the root a finished rollback is replacing.
    #[test]
    fn reset_waits_for_the_restart_after_a_rollback() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(t.path(), "10-mine.conf", "timeout: 4\n");
        let wrote = limine::write_config(&m, &ours());
        assert!(wrote.is_ok(), "{wrote:?}");
        let before = live(t.path());
        let marker = t
            .path()
            .join(crate::rollback::REBOOT_PENDING.trim_start_matches('/'));
        assert!(std::fs::create_dir_all(marker.parent().unwrap_or(t.path())).is_ok());
        assert!(std::fs::write(&marker, "simurvan: restart it now\n").is_ok());
        let got = reset(&m, "timeout");
        assert!(
            matches!(&got, Err(Error::Busy(why)) if why.contains("restart it now")),
            "{got:?}"
        );
        assert_eq!(live(t.path()), before);
        assert!(
            std::fs::read_to_string(
                t.path()
                    .join(DROP_IN.trim_start_matches('/'))
                    .join("10-mine.conf")
            )
            .is_ok_and(|d| d == "timeout: 4\n")
        );
    }

    #[test]
    fn crlf_and_non_ascii_lines_of_the_admin_keep_their_bytes() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        assert!(limine::write_config(&m, &ours()).is_ok());
        let mine =
            "/سیستم قدیمی\r\n    protocol: efi\r\n    path: fslabel(OLD):/EFI/Boot/bootx64.efi\r\n";
        let edited = format!(
            "{}{mine}",
            live(t.path()).replace(
                "timeout: 0\n",
                "timeout: 0\r\ninterface_branding: سیمرغ\r\n"
            )
        );
        assert!(std::fs::write(t.path().join("boot/limine/limine.conf"), &edited).is_ok());
        assert!(limine::write_config(&m, &limine::read_config(&m).expect("reads")).is_ok());
        let text = live(t.path());
        assert!(text.contains("\ninterface_branding: سیمرغ\r\n"), "{text:?}");
        assert!(
            text.ends_with(&format!("# simurvan:end\n{mine}")),
            "{text:?}"
        );
        assert_eq!(limine::read_config(&m).expect("reads").render(), text);
    }

    #[test]
    fn a_config_from_before_the_drop_ins_moves_over_with_nothing_of_the_admins() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        let legacy = "# Written by simurvan (ADR 0021). A kernel parameter added to a cmdline\n# line is kept; `simurvan update` adds only those Simurvan requires (ADR 0029).\ntimeout: 0\n\n/simurvan\n    comment: Simurvan\n    protocol: linux\n    path: boot():/vmlinuz-linux\n    module_path: boot():/initramfs-linux.img\n    cmdline: root=UUID=x rw\n";
        assert!(std::fs::write(t.path().join("boot/limine/limine.conf"), legacy).is_ok());
        let c = limine::read_config(&m).expect("reads");
        assert_eq!(
            c,
            Config {
                layout: Layout::Flat,
                ..ours()
            }
        );
        assert!(limine::write_config(&m, &c).is_ok());
        assert_eq!(adopted(t.path()), None);
        assert!(!t.path().join("etc/simurvan/boot/limine.d").exists());
    }

    /// An editor saving limine.conf while Simurvan writes it: the save is
    /// not written over (ADR 0131), and the next write keeps it.
    #[test]
    fn a_config_saved_meanwhile_is_not_written_over() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        assert!(limine::write_config(&m, &ours()).is_ok());
        let conf = t.path().join("boot/limine/limine.conf");
        let saved = live(t.path()).replace("timeout: 0\n", "timeout: 0\nverbose: yes\n");
        let theirs = saved.clone();
        let at = conf.clone();
        crate::failpoint::meanwhile("limine.config:before-rename", move || {
            assert!(std::fs::write(&at, &theirs).is_ok());
        });
        let mut next = ours();
        next.entries[0].cmdline.push_str(" quiet");
        let got = limine::write_config(&m, &next);
        crate::failpoint::disarm_all();
        assert!(
            matches!(&got, Err(Error::Busy(e)) if e.contains("saved by someone else")),
            "{got:?}"
        );
        assert_eq!(live(t.path()), saved, "the save stays");
        assert!(limine::write_config(&m, &next).is_ok());
        let text = live(t.path());
        assert!(
            text.contains("\nverbose: yes\n") && text.contains("rw quiet\n"),
            "{text}"
        );
    }

    /// No write of Simurvan's takes the root out of the entry every boot
    /// starts (ADR 0131: the boot path is critical).
    #[test]
    fn a_write_that_would_drop_the_root_is_refused() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        assert!(limine::write_config(&m, &ours()).is_ok());
        let before = live(t.path());
        let mut next = ours();
        next.entries[0].cmdline = "rw".into();
        let got = limine::write_config(&m, &next);
        assert!(
            matches!(&got, Err(Error::Invalid(e)) if e.contains("would no longer name the root")),
            "{got:?}"
        );
        assert_eq!(live(t.path()), before);
    }

    #[test]
    fn doctor_names_what_of_the_admins_part_does_nothing() {
        let t = tempfile::tempdir().expect("temp dir");
        let m = machine(t.path());
        drop_in(
            t.path(),
            "10-mine.conf",
            "verbose: yes\nverbose: no\n/old\n    protocol: linux\n    path: boot():/simurvan/slot-a/vmlinuz-linux\n    cmdline: ${ROOTDEV} ${ARCH}\n/gone\n    protocol: linux\n    path: boot():/vmlinuz-linux-zen\n",
        );
        assert!(limine::write_config(&m, &ours()).is_ok());
        let p = problems(&m);
        for want in [
            "`verbose` is set twice",
            "${ROOTDEV} is used but never defined",
            "`old` starts simurvan/slot-a/vmlinuz-linux",
            "`gone` names vmlinuz-linux-zen, which is not on the EFI partition",
        ] {
            assert!(p.iter().any(|x| x.contains(want)), "{want}: {p:?}");
        }
        assert!(
            !p.iter().any(|x| x.contains("ARCH")),
            "a built-in macro: {p:?}"
        );
        // A global option inside an entry does nothing there: said, then
        // moved above the entries at the next write.
        let edited = live(t.path()).replace(
            "    path: boot():/vmlinuz-linux-zen\n",
            "    path: boot():/vmlinuz-linux-zen\nquiet: yes\n",
        );
        assert!(std::fs::write(t.path().join("boot/limine/limine.conf"), &edited).is_ok());
        assert!(
            problems(&m)
                .iter()
                .any(|x| x.contains("`quiet: yes` was inside the entry `gone`"))
        );
        assert!(limine::write_config(&m, &limine::read_config(&m).expect("reads")).is_ok());
        let text = live(t.path());
        assert!(
            text.find("quiet: yes") < text.find("# simurvan:begin"),
            "{text}"
        );
    }
}
