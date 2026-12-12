//! Secrets the installer writes to files: the LUKS passphrase and the
//! recovery key on their way to cryptsetup, the user's password on its way
//! to its hash, a Wi-Fi passphrase for iwd and for the new system's
//! `NetworkManager` (audit IC-10: three copies of one function, each of
//! which followed a symlink and kept the mode of a file already there).

use std::io::Write as _;
use std::os::unix::fs::{DirBuilderExt as _, OpenOptionsExt as _, PermissionsExt as _};
use std::path::Path;

/// Write `text` to `path` as a new file only root can read (0600).
///
/// Whatever is at `path` is removed first and the file is created anew
/// (`O_CREAT | O_EXCL | O_NOFOLLOW`): a symlink planted there is never
/// followed, and a file left there with another mode, or hard-linked from
/// elsewhere, is never written into. `OpenOptions::mode` alone would apply
/// only to a file it creates. When the folder holding `path` is missing it
/// is made with [`private_dir`]; an existing one keeps its mode (iwd's and
/// `NetworkManager`'s own folders are theirs to set).
///
/// # Errors
///
/// Names the file or folder that could not be removed, made or written.
pub(crate) fn write_secret(path: &Path, text: &str) -> Result<(), String> {
    if let Some(dir) = path.parent()
        && !dir.is_dir()
    {
        private_dir(dir)?;
    }
    match std::fs::remove_file(path) {
        Err(e) if e.kind() != std::io::ErrorKind::NotFound => {
            return Err(format!(
                "{}: cannot remove what is there: {e}",
                path.display()
            ));
        }
        _ => {}
    }
    let mut f = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .custom_flags(rustix::fs::OFlags::NOFOLLOW.bits().cast_signed())
        .mode(0o600)
        .open(path)
        .map_err(|e| format!("{}: {e}", path.display()))?;
    f.write_all(text.as_bytes())
        .map_err(|e| format!("{}: {e}", path.display()))
}

/// `dir` as a folder only root can enter (0700), made when it is missing
/// (the folders above it are made as usual) and set to 0700 when it is
/// there already: an earlier run, or an older installer, may have left it
/// with another mode. A symlink or a file in its place is refused, never
/// followed.
///
/// # Errors
///
/// Names the folder that could not be made or set, or what stands in its
/// place.
pub(crate) fn private_dir(dir: &Path) -> Result<(), String> {
    if let Some(up) = dir.parent() {
        std::fs::create_dir_all(up).map_err(|e| format!("{}: {e}", up.display()))?;
    }
    match std::fs::DirBuilder::new().mode(0o700).create(dir) {
        Err(e) if e.kind() != std::io::ErrorKind::AlreadyExists => {
            return Err(format!("{}: {e}", dir.display()));
        }
        _ => {}
    }
    let md = std::fs::symlink_metadata(dir).map_err(|e| format!("{}: {e}", dir.display()))?;
    if !md.is_dir() {
        return Err(format!(
            "{} is not a folder (a link or a file is in its place): remove it and start again",
            dir.display()
        ));
    }
    // 0700 exactly: the umask may have taken bits off a new folder, and an
    // existing one may have any mode.
    std::fs::set_permissions(dir, std::fs::Permissions::from_mode(0o700))
        .map_err(|e| format!("{}: {e}", dir.display()))
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir cannot be made"
    )]
    use super::*;
    use std::os::unix::fs::symlink;

    fn mode(p: &Path) -> u32 {
        std::fs::symlink_metadata(p).map_or(0, |m| m.permissions().mode() & 0o7777)
    }

    /// Audit IC-10: a symlink planted where the secret goes was followed,
    /// and the passphrase written into whatever it named.
    #[test]
    fn a_symlink_in_the_way_is_replaced_never_written_through() {
        let t = tempfile::tempdir().expect("temp dir");
        let elsewhere = t.path().join("elsewhere");
        std::fs::write(&elsewhere, "kept\n").expect("write");
        let key = t.path().join("work/luks-key");
        std::fs::create_dir_all(t.path().join("work")).expect("mkdir");
        symlink(&elsewhere, &key).expect("symlink");
        assert!(write_secret(&key, "passphrase").is_ok());
        assert_eq!(
            std::fs::read_to_string(&elsewhere).ok().as_deref(),
            Some("kept\n")
        );
        assert!(std::fs::symlink_metadata(&key).is_ok_and(|m| m.file_type().is_file()));
        assert_eq!(
            std::fs::read_to_string(&key).ok().as_deref(),
            Some("passphrase")
        );
    }

    /// Audit IC-10: a file already there kept its own mode (the 0600 of
    /// `OpenOptions::mode` applies only to a file it creates).
    #[test]
    fn a_file_already_there_ends_readable_by_root_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let key = t.path().join("luks-key");
        std::fs::write(&key, "old, longer than the new one\n").expect("write");
        std::fs::set_permissions(&key, std::fs::Permissions::from_mode(0o644)).expect("chmod");
        assert!(write_secret(&key, "new").is_ok());
        assert_eq!(mode(&key), 0o600);
        assert_eq!(std::fs::read_to_string(&key).ok().as_deref(), Some("new"));
    }

    /// The installer's scratch folder is root's alone whatever an earlier
    /// run left, and a link in its place is refused, never followed.
    #[test]
    fn the_private_folder_is_set_to_root_alone_and_never_a_link() {
        let t = tempfile::tempdir().expect("temp dir");
        let work = t.path().join("install");
        std::fs::create_dir(&work).expect("mkdir");
        std::fs::set_permissions(&work, std::fs::Permissions::from_mode(0o755)).expect("chmod");
        assert!(private_dir(&work).is_ok());
        assert_eq!(mode(&work), 0o700);
        let elsewhere = t.path().join("elsewhere");
        std::fs::create_dir(&elsewhere).expect("mkdir");
        std::fs::set_permissions(&elsewhere, std::fs::Permissions::from_mode(0o755))
            .expect("chmod");
        let link = t.path().join("linked");
        symlink(&elsewhere, &link).expect("symlink");
        let r = private_dir(&link);
        assert!(
            r.as_ref().is_err_and(|e| e.contains("is not a folder")),
            "{r:?}"
        );
        assert_eq!(mode(&elsewhere), 0o755);
    }

    /// The folder a secret goes into, when it has to be made, is made for
    /// root alone.
    #[test]
    fn a_missing_folder_is_made_for_root_alone() {
        let t = tempfile::tempdir().expect("temp dir");
        let key = t.path().join("run/simurvan/install/pw");
        assert!(write_secret(&key, "pw").is_ok());
        assert_eq!(mode(&t.path().join("run/simurvan/install")), 0o700);
        assert_eq!(mode(&key), 0o600);
    }
}
