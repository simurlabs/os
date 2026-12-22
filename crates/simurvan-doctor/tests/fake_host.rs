#![allow(clippy::expect_used, clippy::panic, clippy::unwrap_used)]

use simurvan_doctor::{Host, Status, overall, run_all};
use std::fs;
use std::path::Path;

fn write(root: &Path, rel: &str, text: &str) {
    let p = root.join(rel);
    fs::create_dir_all(p.parent().expect("parent")).expect("mkdir");
    fs::write(p, text).expect("write");
}

fn exe(dir: &Path, name: &str) {
    use std::os::unix::fs::PermissionsExt;
    let p = dir.join(name);
    fs::write(&p, "#!/bin/sh\n").expect("write");
    fs::set_permissions(&p, fs::Permissions::from_mode(0o755)).expect("chmod");
}

fn healthy() -> (tempfile::TempDir, Host) {
    let t = tempfile::tempdir().expect("tmp");
    let r = t.path();
    write(r, "etc/os-release", "NAME=\"Arch Linux\"\nID=arch\n");
    fs::create_dir_all(r.join("sys/firmware/efi")).expect("efi");
    // A machine still on systemd-boot (ADR 0010): the boot check passes it.
    fs::create_dir_all(r.join("boot/loader/entries")).expect("loader entries");
    write(
        r,
        "proc/self/mounts",
        "/dev/sda2 / btrfs rw,subvol=/@ 0 0\n",
    );
    // The simurvan layout: @ at /, @snapshots at /.snapshots, by name.
    write(
        r,
        "proc/self/mountinfo",
        "36 1 0:30 /@ / rw - btrfs /dev/sda2 rw,subvol=/@\n38 36 0:30 /@snapshots /.snapshots rw - btrfs /dev/sda2 rw,subvol=/@snapshots\n",
    );
    write(
        r,
        "etc/fstab",
        "UUID=a / btrfs rw,subvol=/@ 0 0\nUUID=a /.snapshots btrfs rw,subvol=/@snapshots 0 0\n",
    );
    write(r, "etc/snapper/configs/root", "SUBVOLUME=\"/\"\n");
    write(
        r,
        "etc/snapper/filters/simurvan.txt",
        "/var/lib/simurvan/update\n",
    );
    let bin = r.join("usr/bin");
    fs::create_dir_all(&bin).expect("bin");
    for b in [
        "pacman",
        "snapper",
        "Hyprland",
        "quickshell",
        "foot",
        "fuzzel",
        "nautilus",
        "chromium",
        "nvim",
        // Firmware versions and updates (ADR 0221).
        "fwupdmgr",
    ] {
        exe(&bin, b);
    }
    let cfg = r.join("home/u/.config/simurvan/system.toml");
    write(
        r,
        "home/u/.config/simurvan/system.toml",
        simurvan_config::EXAMPLE,
    );
    // A sealed system part: one empty file and its checksum.
    write(r, "usr/share/simurvan/hypr/simurvan.lua", "");
    write(
        r,
        "usr/share/simurvan/MANIFEST.sha256",
        "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855  ./hypr/simurvan.lua\n",
    );
    let host = Host {
        root: r.to_path_buf(),
        path_dirs: vec![bin],
        config_path: Some(cfg),
        config_owner: None,
        arch: simurvan_system::Arch::X86_64,
    };
    (t, host)
}

fn status_of(host: &Host, id: &str) -> Status {
    run_all(host)
        .into_iter()
        .find(|r| r.id == id)
        .map(|r| r.status)
        .expect("check exists")
}

#[test]
fn healthy_machine_passes_everything() {
    let (_t, host) = healthy();
    let results = run_all(&host);
    assert_eq!(overall(&results), Status::Pass, "{results:#?}");
}

#[test]
fn ext4_root_fails() {
    let (t, host) = healthy();
    write(t.path(), "proc/self/mounts", "/dev/sda2 / ext4 rw 0 0\n");
    assert_eq!(status_of(&host, "root-fs"), Status::Fail);
}

#[test]
fn another_system_fails_and_derivative_warns() {
    let (t, host) = healthy();
    write(
        t.path(),
        "etc/os-release",
        "ID=otheros\nID_LIKE=otherbase\n",
    );
    assert_eq!(status_of(&host, "os"), Status::Fail);
    write(t.path(), "etc/os-release", "ID=archderived\nID_LIKE=arch\n");
    assert_eq!(status_of(&host, "os"), Status::Warn);
}

#[test]
fn simurvan_live_passes_only_on_arch() {
    let (t, host) = healthy();
    write(
        t.path(),
        "etc/os-release",
        "NAME=\"Simurvan\"\nID=simurvan\nID_LIKE=arch\nVARIANT_ID=live\n",
    );
    assert_eq!(status_of(&host, "os"), Status::Pass);
    write(
        t.path(),
        "etc/os-release",
        "ID=simurvan\nID_LIKE=otherbase\n",
    );
    assert_eq!(status_of(&host, "os"), Status::Fail);
    write(t.path(), "etc/os-release", "ID=simurvan\n");
    assert_eq!(status_of(&host, "os"), Status::Fail);
}

#[test]
fn bios_boot_fails() {
    let (t, host) = healthy();
    fs::remove_dir_all(t.path().join("sys/firmware/efi")).expect("rm");
    assert_eq!(status_of(&host, "uefi"), Status::Fail);
}

#[test]
fn missing_snapper_fails_but_missing_hyprland_warns() {
    let (t, host) = healthy();
    fs::remove_file(t.path().join("usr/bin/snapper")).expect("rm");
    fs::remove_file(t.path().join("usr/bin/Hyprland")).expect("rm");
    assert_eq!(status_of(&host, "snapper"), Status::Fail);
    assert_eq!(status_of(&host, "hyprland"), Status::Warn);
}

#[test]
fn non_executable_file_is_not_a_binary() {
    use std::os::unix::fs::PermissionsExt;
    let (t, host) = healthy();
    let p = t.path().join("usr/bin/snapper");
    fs::set_permissions(&p, fs::Permissions::from_mode(0o644)).expect("chmod");
    assert_eq!(status_of(&host, "snapper"), Status::Fail);
}

#[test]
fn config_states() {
    let (t, host) = healthy();
    let cfg = host.config_path.clone().expect("cfg");
    fs::write(&cfg, "schema_version = 9\n").expect("write");
    assert_eq!(status_of(&host, "config"), Status::Fail);
    fs::remove_file(&cfg).expect("rm");
    assert_eq!(status_of(&host, "config"), Status::Warn);
    drop(t);
}

/// Audit RX-CL-1: the config row is one line that quotes nothing of the
/// file. Under `sudo` (`config_owner`) a link to a file the person does
/// not own and a FIFO are refused at once; without it, a file that is not
/// toml is named, not printed.
#[test]
fn the_config_row_is_one_line_that_quotes_nothing_of_the_file() {
    use std::os::unix::fs::MetadataExt as _;
    let (t, mut host) = healthy();
    let me = fs::metadata(t.path()).expect("meta").uid();
    let cfg = host.config_path.clone().expect("cfg");
    let row = |host: &Host| {
        run_all(host)
            .into_iter()
            .find(|r| r.id == "config")
            .expect("config row")
    };
    let quiet = |r: &simurvan_doctor::CheckResult| {
        let text = r.to_string();
        assert_eq!(r.status, Status::Fail, "{text}");
        assert!(!r.summary.contains('\n'), "{text}");
        assert!(!text.contains("SECRET"), "{text}");
    };
    fs::write(&cfg, "schema_version = 1\nroot:$6$SECRET:19000::\n").expect("write");
    quiet(&row(&host));

    let secret = t.path().join("secret");
    fs::write(&secret, "schema_version = 1\nroot:$6$SECRET:19000::\n").expect("write");
    fs::remove_file(&cfg).expect("rm");
    std::os::unix::fs::symlink(&secret, &cfg).expect("link");
    host.config_owner = Some(me + 1);
    quiet(&row(&host));

    fs::remove_file(&cfg).expect("rm");
    assert!(
        std::process::Command::new("mkfifo")
            .arg(&cfg)
            .status()
            .is_ok_and(|s| s.success())
    );
    host.config_owner = Some(me);
    quiet(&row(&host));

    fs::remove_file(&cfg).expect("rm");
    fs::write(&cfg, simurvan_config::EXAMPLE).expect("write");
    assert_eq!(row(&host).status, Status::Pass);
}

#[test]
fn snapshots_inside_root_fail_the_rollback_check() {
    let (t, host) = healthy();
    write(
        t.path(),
        "proc/self/mountinfo",
        "36 1 0:30 /@ / rw - btrfs /dev/sda2 rw,subvol=/@\n",
    );
    assert_eq!(status_of(&host, "rollback"), Status::Fail);
}

#[test]
fn an_interrupted_update_fails_until_recovered() {
    let (t, host) = healthy();
    write(
        t.path(),
        "var/lib/simurvan/update/journal",
        "version=1\nphase=pacman\npre=4\n",
    );
    assert_eq!(status_of(&host, "update"), Status::Fail);
    write(
        t.path(),
        "var/lib/simurvan/update/journal",
        "version=1\nphase=finished\nresult=updated\n",
    );
    assert_eq!(status_of(&host, "update"), Status::Pass);
    write(t.path(), "var/lib/simurvan/update/journal", "junk");
    assert_eq!(status_of(&host, "update"), Status::Fail);
}

#[test]
fn a_missing_snapper_filter_fails_the_update_check() {
    let (t, host) = healthy();
    fs::remove_file(t.path().join("etc/snapper/filters/simurvan.txt")).expect("rm");
    assert_eq!(status_of(&host, "update"), Status::Fail);
}

#[test]
fn a_missing_default_app_warns_with_its_package() {
    let (t, host) = healthy();
    fs::remove_file(t.path().join("usr/bin/nvim")).expect("rm");
    let r = run_all(&host)
        .into_iter()
        .find(|r| r.id == "apps")
        .expect("apps");
    assert_eq!(r.status, Status::Warn);
    assert!(r.hint.contains("sudo pacman -S neovim"), "{r}");
}

#[test]
fn a_missing_chromium_is_a_note_until_it_comes_online() {
    let (t, host) = healthy();
    fs::remove_file(t.path().join("usr/bin/chromium")).expect("rm");
    let r = run_all(&host)
        .into_iter()
        .find(|r| r.id == "apps")
        .expect("apps");
    assert_eq!(r.status, Status::Pass);
    assert!(r.summary.contains("pending: chromium"), "{r}");
}

fn app_data(host: &Host) -> simurvan_doctor::CheckResult {
    run_all(host)
        .into_iter()
        .find(|r| r.id == "app-data")
        .expect("check exists")
}

#[test]
fn app_data_left_in_a_kept_root_is_said_with_the_command_that_brings_it_in() {
    let (t, host) = healthy();
    let r = t.path();
    assert_eq!(status_of(&host, "app-data"), Status::Pass);
    write(r, "proc/sys/kernel/random/boot_id", "b1\n");
    write(
        r,
        ".snapshots/.simurvan-carry.d/20261222T000000Z",
        "version=1\nid=20261222T000000Z\nnumber=5\nboot=b0\nasked=0\n",
    );
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert!(c.summary.contains("@.broken-20261222T000000Z"), "{c}");
    assert_eq!(
        c.details,
        ["sudo simurvan rollback --bring-back @.broken-20261222T000000Z"]
    );
    // In the boot of the rollback itself it moves at shutdown.
    write(r, "proc/sys/kernel/random/boot_id", "b0\n");
    assert_eq!(status_of(&host, "app-data"), Status::Pass);
    // A move that left a place behind, and data a newer version wrote.
    fs::remove_file(r.join(".snapshots/.simurvan-carry.d/20261222T000000Z")).expect("rm");
    write(
        r,
        "var/lib/simurvan/appdata/last-carry",
        "version=1\nrollback=5\nfrom=@.broken-x\nmoved=/var/lib/postgres/data\nnewer=/var/lib/postgres/data postgresql 17.0-1 16.1-1\n",
    );
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert_eq!(
        c.details,
        ["/var/lib/postgres/data: last written by postgresql 17.0-1; this system has 16.1-1"]
    );
    write(
        r,
        "var/lib/simurvan/appdata/last-carry",
        "version=1\nrollback=5\nfrom=@.broken-x\nleft=/var/lib/docker it holds btrfs subvolumes of its own\n",
    );
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert!(c.summary.contains("@.broken-x"), "{c}");
    // Two kept roots carried in one boot: each part says its own.
    write(
        r,
        "var/lib/simurvan/appdata/last-carry",
        "version=1\nboot=b1\nrollback=5\nfrom=@.broken-x\nmoved=/srv/www\nrollback=0\nfrom=@.broken-y\nleft=/var/lib/docker it holds btrfs subvolumes of its own\n",
    );
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert_eq!(
        c.summary, "1 data places are still only in @.broken-y",
        "{c}"
    );
    assert_eq!(
        c.details[1..],
        ["sudo simurvan rollback --bring-back @.broken-y"]
    );
}

/// Audit A3: every kept root whose data still waits is said, each with the
/// command that brings it in, whatever else waits beside it.
#[test]
fn every_kept_root_whose_app_data_waits_is_said() {
    let (t, host) = healthy();
    let r = t.path();
    write(r, "proc/sys/kernel/random/boot_id", "b2\n");
    for (id, boot, asked) in [
        ("20261222T000000Z", "b0", 0),
        ("20261223T000000Z", "b1", 0),
        ("20261224T000000Z", "b2", 0),
        ("20261225T000000Z", "", 1),
    ] {
        write(
            r,
            &format!(".snapshots/.simurvan-carry.d/{id}"),
            &format!("version=1\nid={id}\nnumber=5\nboot={boot}\nasked={asked}\n"),
        );
    }
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert!(
        c.summary
            .ends_with("still only in @.broken-20261222T000000Z, @.broken-20261223T000000Z"),
        "{c}"
    );
    assert_eq!(
        c.details,
        [
            "sudo simurvan rollback --bring-back @.broken-20261222T000000Z",
            "sudo simurvan rollback --bring-back @.broken-20261223T000000Z"
        ]
    );
    // Once those came, the one asked for is said; then the one due at
    // this shutdown.
    for id in ["20261222T000000Z", "20261223T000000Z"] {
        fs::remove_file(r.join(format!(".snapshots/.simurvan-carry.d/{id}"))).expect("rm");
    }
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert!(
        c.summary
            .contains("@.broken-20261225T000000Z moves in at the next boot"),
        "{c}"
    );
    fs::remove_file(r.join(".snapshots/.simurvan-carry.d/20261225T000000Z")).expect("rm");
    assert_eq!(status_of(&host, "app-data"), Status::Pass);
}

#[test]
fn an_unreadable_app_data_record_is_said() {
    let (t, host) = healthy();
    write(
        t.path(),
        ".snapshots/.simurvan-carry.d/20261222T000000Z",
        "version=9\n",
    );
    let c = app_data(&host);
    assert_eq!(c.status, Status::Warn, "{c}");
    assert!(c.summary.contains("cannot be read"), "{c}");
    assert_eq!(
        c.details,
        ["/.snapshots/.simurvan-carry.d/20261222T000000Z"]
    );
}
