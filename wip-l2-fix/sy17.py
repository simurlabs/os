from common import patch

patch('crates/simurvan-system/src/layout.rs', [
    ('''//! losing them. `/etc/fstab` must mount by `subvol=` only: a `subvolid=`
//! would pin the old `@` and the restored one would not mount.''',
     '''//! losing them. `/etc/fstab` must mount by `subvol=` only: a `subvolid=`
//! would pin the old `@` and the restored one would not mount. And every
//! boot must name `@` (`rootflags=subvol=@`): a kernel command line without
//! it mounts btrfs's default subvolume, which a rollback does not move.'''),
    ('''    if let Some(entry) = pinned_boot_entries(m).first() {
        return Err(Error::Layout(format!(
            "the boot entry {entry} picks the root by subvolid=; a restored @ gets a new id and would not boot. Use rootflags=subvol=@"
        )));
    }
    Ok(Layout {''',
     '''    if let Some(entry) = pinned_boot_entries(m).first() {
        return Err(Error::Layout(format!(
            "the boot entry {entry} picks the root by subvolid=; a restored @ gets a new id and would not boot. Use rootflags=subvol=@"
        )));
    }
    if let Some(entry) = unnamed_root_entries(m).first() {
        return Err(Error::Layout(format!(
            "{entry} does not name the root subvolume (no rootflags=subvol=@): it starts btrfs's default subvolume, which `simurvan rollback` does not change, so after a rollback it would start the old root. Add rootflags=subvol=@ to its kernel command line"
        )));
    }
    Ok(Layout {'''),
    ('''/// btrfs lines of an fstab that pin a subvolume by `subvolid=`.''',
     '''/// Whether a kernel command line names [`ROOT_SUBVOL`] as the root: its
/// last `rootflags=` (the one the kernel uses) holds `subvol=@` or
/// `subvol=/@`.
pub fn names_root_subvol(cmdline: &str) -> bool {
    cmdline
        .split_whitespace()
        .filter_map(|w| w.strip_prefix("rootflags="))
        .next_back()
        .is_some_and(|flags| {
            flags.split(',').any(|o| {
                o.strip_prefix("subvol=")
                    .is_some_and(|v| v.trim_start_matches('/') == ROOT_SUBVOL)
            })
        })
}

/// Whether a kernel command line starts a Linux root at all (`root=`): a
/// firmware tool's entry names none, and needs no subvolume.
fn starts_a_root(cmdline: &str) -> bool {
    cmdline.split_whitespace().any(|w| w.starts_with("root="))
}

/// What boots, or would boot, a root without naming [`ROOT_SUBVOL`]
/// ([`names_root_subvol`]): systemd-boot's entries (all their `options`
/// lines are one command line), each entry of Limine's config by title, and
/// this boot itself (`/proc/cmdline`). Proving it from the files needs no
/// `btrfs subvolume get-default` call: a boot that names `@` does not
/// depend on the default subvolume at all (audit SY-17).
fn unnamed_root_entries<E: Exec>(m: &Machine<E>) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    if let Ok(d) = std::fs::read_dir(m.path("/boot/loader/entries")) {
        let mut entries: Vec<(String, String)> = d
            .filter_map(Result::ok)
            .filter_map(|e| {
                let text = std::fs::read_to_string(e.path()).ok()?;
                let options: Vec<&str> = text
                    .lines()
                    .filter_map(|l| l.trim_start().strip_prefix("options"))
                    .filter(|rest| rest.starts_with(char::is_whitespace))
                    .collect();
                Some((
                    e.file_name().to_string_lossy().into_owned(),
                    options.join(" "),
                ))
            })
            .collect();
        entries.sort();
        out.extend(
            entries
                .into_iter()
                .filter(|(_, cmdline)| starts_a_root(cmdline) && !names_root_subvol(cmdline))
                .map(|(name, _)| format!("the boot entry {name}")),
        );
    }
    // Limine's config, read as `limine::Config::parse` reads it (names not
    // case sensitive, `kernel_cmdline` another name for `cmdline`), each
    // command line under the entry title above it.
    if let Ok(text) = std::fs::read_to_string(m.path("/boot/limine/limine.conf")) {
        let mut title = String::new();
        for line in text.lines().map(str::trim) {
            if line.starts_with('#') {
                continue;
            }
            if let Some(t) = line.strip_prefix('/') {
                title = t.trim_start_matches('/').trim().to_owned();
                continue;
            }
            let Some((key, value)) = line.split_once(':') else {
                continue;
            };
            if matches!(
                key.trim().to_ascii_lowercase().as_str(),
                "cmdline" | "kernel_cmdline"
            ) && starts_a_root(value)
                && !names_root_subvol(value)
            {
                out.push(format!("limine/limine.conf's entry {title}"));
            }
        }
    }
    if let Ok(running) = std::fs::read_to_string(m.path("/proc/cmdline"))
        && starts_a_root(&running)
        && !names_root_subvol(&running)
    {
        out.push("this boot (/proc/cmdline)".to_owned());
    }
    out
}

/// btrfs lines of an fstab that pin a subvolume by `subvolid=`.'''),
])
print('sy17 applied')
