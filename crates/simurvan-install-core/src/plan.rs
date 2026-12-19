//! The install plan: everything that will happen, in words, and the one way
//! to a plan the install steps accept.

use crate::Error;
use crate::answers::{Answers, Install};
use crate::disks::{Disk, Gap, Part, human};

/// The EFI system partition's size (ADR 0021: room for the kernel, two
/// slots and the fallback initramfs).
pub const ESP_SIZE: u64 = 1 << 30;
/// Btrfs subvolumes and where they are mounted: today's layout
/// (`simurvan-system::layout`), `@snapshots` outside `@` so a rollback that
/// replaces `@` keeps them.
pub const SUBVOLUMES: [(&str, &str); 5] = [
    ("@", "/"),
    ("@home", "/home"),
    ("@snapshots", "/.snapshots"),
    ("@log", "/var/log"),
    ("@pkg", "/var/cache/pacman/pkg"),
];

/// Where on the disk Simurvan goes.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Target {
    /// The whole disk, erased: partitions 1 (ESP) and 2.
    Disk,
    /// Inside `gap` only (ADR 0023 decision 1): `reclaim` are Simurvan's
    /// own partitions from an unfinished run inside that gap, as the plan
    /// was made (step 1 removes what the table holds then, audit IC-2);
    /// the new ESP and root take partition numbers `esp` and `root`.
    Free {
        gap: Gap,
        reclaim: Vec<u32>,
        esp: u32,
        root: u32,
    },
}

/// What the user chose, with the disk it applies to.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Plan {
    pub disk: Disk,
    pub answers: Answers,
    pub target: Target,
}

/// A plan the user confirmed: on the installer's summary (ADR 0069), or
/// unattended by `ERASE` repeating the disk's path. The install steps take
/// only this, so nothing can erase a disk without it, and its answers were
/// checked on the way ([`Answers::check_live`], audit IC-5): a hostname,
/// time zone or user name the steps would write or run is never one no
/// check passed.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Confirmed(Plan);

impl Confirmed {
    pub fn plan(&self) -> &Plan {
        &self.0
    }
}

impl Plan {
    /// A plan for `answers` on one of `disks`.
    ///
    /// # Errors
    ///
    /// Fails when the chosen disk is unknown or may not be erased.
    pub fn new(disks: &[Disk], answers: Answers) -> Result<Self, Error> {
        let disk = disks
            .iter()
            .find(|d| d.path == answers.disk)
            .ok_or_else(|| {
                Error::Disk(format!("{} is not a disk on this machine", answers.disk))
            })?;
        if let Some(why) = &disk.refused {
            return Err(Error::Disk(format!(
                "{} cannot be installed to: {why}",
                disk.path
            )));
        }
        let target = match answers.install {
            Install::Disk => Target::Disk,
            Install::Free => {
                let gap = disk.free_space().map_err(|why| {
                    Error::Disk(format!(
                        "{}: no room next to what is there: {why}",
                        disk.path
                    ))
                })?;
                let t = disk.table.clone().unwrap_or_default();
                // Only an unfinished Simurvan partition inside the chosen
                // gap is this plan's to remove: "nothing outside it is
                // written" (audit IC-2). One in another gap keeps its
                // number, so the new partitions never take it.
                let reclaim: Vec<u32> = t
                    .reclaim_at
                    .iter()
                    .filter(|(_, first, last)| *first >= gap.start && *last <= gap.end)
                    .map(|(n, _, _)| *n)
                    .collect();
                let mut free =
                    (1..=128u32).filter(|n| !t.numbers.contains(n) || reclaim.contains(n));
                let (Some(esp), Some(root)) = (free.next(), free.next()) else {
                    return Err(Error::Disk(format!(
                        "{}: no free partition numbers",
                        disk.path
                    )));
                };
                Target::Free {
                    gap,
                    reclaim,
                    esp,
                    root,
                }
            }
        };
        Ok(Self {
            disk: disk.clone(),
            answers,
            target,
        })
    }

    /// Whether the whole disk is erased.
    pub fn erases(&self) -> bool {
        self.target == Target::Disk
    }

    /// Whether the plan removes `p`: one of its disk's partitions that is
    /// Simurvan's own from an unfinished run inside the chosen gap
    /// ([`Target::Free`]'s `reclaim`). Never on a whole-disk install,
    /// which erases them all anyway.
    pub fn reclaims(&self, p: &Part) -> bool {
        match &self.target {
            Target::Free { reclaim, .. } => p
                .path
                .strip_prefix(self.disk.path.as_str())
                .map(|r| r.trim_start_matches('p'))
                .and_then(|r| r.parse::<u32>().ok())
                .is_some_and(|n| reclaim.contains(&n)),
            Target::Disk => false,
        }
    }

    /// The heading over [`Plan::erased`].
    pub fn disk_heading(&self) -> &'static str {
        if self.erases() {
            "Erased, all of it"
        } else {
            "Kept as it is: nothing on these partitions is touched"
        }
    }

    /// What will be erased: the disk, and each partition on it.
    pub fn erased(&self) -> Vec<String> {
        let d = &self.disk;
        let mut out = vec![format!(
            "{}  {}  {}{}",
            d.path,
            human(d.size),
            d.model.as_deref().unwrap_or("(no model name)"),
            d.serial
                .as_deref()
                .map(|s| format!("  serial {s}"))
                .unwrap_or_default()
        )];
        if d.parts.is_empty() {
            out.push("no partitions on it".into());
        }
        for p in d.parts.iter().filter(|p| !self.reclaims(p)) {
            let mut what = vec![human(p.size)];
            what.extend(p.fstype.clone());
            what.extend(p.label.as_ref().map(|l| format!("\"{l}\"")));
            out.push(format!("{}  {}", p.path, what.join("  ")));
        }
        out
    }

    /// What the person must know before confirming, each partition named
    /// by its path (`--plan`, the unattended install).
    pub fn warnings(&self) -> Vec<String> {
        self.warnings_naming(|p| p.path.clone())
    }

    /// [`Self::warnings`] with each partition named by `name`: the
    /// installer's summary says it in words, not as a path (ADR 0069).
    pub fn warnings_naming(&self, name: impl Fn(&Part) -> String) -> Vec<String> {
        let mut out = Vec::new();
        if let Some(b) = self.disk.bitlocker() {
            let b = name(b);
            out.push(if self.erases() {
                format!(
                    "{b} is encrypted with BitLocker: erasing it loses its files for good, recovery key or not."
                )
            } else {
                format!(
                    "{b} is encrypted with BitLocker. Before installing, in the system that encrypted it: Manage BitLocker, Suspend protection; or have its recovery key at hand. That system may ask for it once the boot order changes."
                )
            });
        }
        out
    }

    /// What will be written, in order.
    pub fn actions(&self) -> Vec<String> {
        let a = &self.answers;
        let subvols: Vec<&str> = SUBVOLUMES.iter().map(|(s, _)| *s).collect();
        let fs = if a.encrypt {
            format!(
                "encrypted (LUKS2, Argon2id; a recovery key shown at the end), btrfs inside with {}",
                subvols.join(" ")
            )
        } else {
            format!("btrfs with {}", subvols.join(" "))
        };
        let mut out: Vec<String> = match &self.target {
            Target::Disk => self
                .disk
                .held
                .iter()
                .rev()
                .map(|h| {
                    format!(
                        "Stop {} {} (its data is erased with the disk)",
                        h.what(),
                        h.path
                    )
                })
                .collect(),
            Target::Free { .. } => Vec::new(),
        };
        out.extend(match &self.target {
            Target::Disk => vec![
                format!(
                    "Erase all of {} and write a new GPT partition table",
                    self.disk.path
                ),
                format!(
                    "Partition 1: EFI system partition, {}, FAT32, mounted at /boot",
                    human(ESP_SIZE)
                ),
                format!(
                    "Partition 2: the rest, {}, {fs}",
                    human(self.disk.size.saturating_sub(ESP_SIZE + (2 << 20)))
                ),
            ],
            Target::Free {
                gap,
                reclaim,
                esp,
                root,
            } => {
                let mut v = vec![format!(
                    "Use the free space on {}: {} (sectors {} to {}); nothing outside it is written",
                    self.disk.path,
                    human(gap.bytes()),
                    gap.start,
                    gap.end
                )];
                if !reclaim.is_empty() {
                    v.push(format!(
                        "Remove Simurvan's partitions from an unfinished install: {}",
                        reclaim
                            .iter()
                            .map(u32::to_string)
                            .collect::<Vec<_>>()
                            .join(", ")
                    ));
                }
                v.push(format!(
                    "Partition {esp}: Simurvan's own EFI system partition, {}, FAT32, mounted at /boot",
                    human(ESP_SIZE)
                ));
                v.push(format!(
                    "Partition {root}: the rest of the free space, {}, {fs}",
                    human(gap.bytes().saturating_sub(ESP_SIZE))
                ));
                v
            }
        });
        out.extend([
            "Install Simurvan from its packages as of its snapshot day".into(),
            "Install the Limine boot loader with a fallback to the previous kernel".into(),
            if a.fullname.is_empty() {
                format!("Create the user {} (administrator, with sudo)", a.username)
            } else {
                format!(
                    "Create the user {} for {} (administrator, with sudo)",
                    a.username, a.fullname
                )
            },
            format!(
                "Computer name {}, time zone {}, keyboard {}",
                a.hostname, a.timezone, a.keymap
            ),
            "Other systems found on this machine go into the boot menu".into(),
        ]);
        out
    }

    /// Confirm on the installer's summary (ADR 0069): `shown` is the plan
    /// the summary drew, and only that plan, unchanged, is confirmed, its
    /// answers checked against the live system at `live` (`/`).
    ///
    /// # Errors
    ///
    /// Fails, changing nothing, when this plan is not the one shown (an
    /// answer or the disk changed after the summary was drawn), or an
    /// answer is not acceptable (`Error::Answer`).
    pub fn confirm_shown(self, shown: &Self, live: &std::path::Path) -> Result<Confirmed, Error> {
        if self == *shown {
            self.answers.check_live(live)?;
            Ok(Confirmed(self))
        } else {
            Err(Error::Answer(
                "the plan changed after the summary was shown: nothing was changed, look at it again"
                    .into(),
            ))
        }
    }

    /// Confirm unattended with `ERASE`: it must be the disk's path, exactly.
    ///
    /// # Errors
    ///
    /// Fails, changing nothing, when it is anything else.
    pub fn confirm(self, typed: &str, live: &std::path::Path) -> Result<Confirmed, Error> {
        if typed == self.disk.path {
            self.answers.check_live(live)?;
            Ok(Confirmed(self))
        } else {
            Err(Error::Answer(format!(
                "you typed `{typed}`, not {}: nothing was changed",
                self.disk.path
            )))
        }
    }
}

#[cfg(test)]
mod tests {
    #![allow(
        clippy::expect_used,
        reason = "a test fails loudly when its temp dir or fixture cannot be made"
    )]
    use super::*;

    pub(crate) fn disk() -> Disk {
        Disk {
            path: "/dev/vda".into(),
            size: 40 << 30,
            model: Some("QEMU HARDDISK".into()),
            serial: Some("S1".into()),
            wwn: None,
            id_link: None,
            transport: None,
            removable: false,
            read_only: false,
            parts: vec![Part {
                path: "/dev/vda1".into(),
                size: 40 << 30,
                fstype: Some("ext4".into()),
                label: Some("data".into()),
                mountpoints: vec![],
            }],
            refused: None,
            table: None,
            held: vec![],
        }
    }
    fn answers() -> Answers {
        Answers {
            disk: "/dev/vda".into(),
            username: "saman".into(),
            password: "x".into(),
            erase: "/dev/vda".into(),
            ..Answers::default()
        }
    }

    #[test]
    fn bitlocker_is_named_before_the_confirmation() {
        let mut d = disk();
        d.parts[0].fstype = Some("BitLocker".into());
        let p = Plan::new(&[d], answers()).expect("fixture plan");
        let w = p.warnings();
        assert_eq!(w.len(), 1);
        assert!(
            w[0].contains("/dev/vda1 is encrypted with BitLocker") && w[0].contains("for good")
        );
        assert!(Plan::new(&[disk()], answers()).is_ok_and(|p| p.warnings().is_empty()));
    }

    #[test]
    fn an_erase_says_it_stops_the_old_volumes_first() {
        let mut d = disk();
        d.held = vec![
            crate::disks::Holder {
                path: "/dev/mapper/old".into(),
                kind: "crypt".into(),
            },
            crate::disks::Holder {
                path: "/dev/mapper/vg-root".into(),
                kind: "lvm".into(),
            },
        ];
        let p = Plan::new(&[d], answers());
        assert!(p.is_ok());
        let Ok(p) = p else { return };
        let a = p.actions();
        assert!(
            a[0].starts_with("Stop an old LVM volume /dev/mapper/vg-root"),
            "{a:?}"
        );
        assert!(a[1].starts_with("Stop an unlocked encrypted volume /dev/mapper/old"));
        assert!(a[2].starts_with("Erase all of /dev/vda"));
    }

    #[test]
    fn says_what_is_erased_and_what_is_written() {
        let p = Plan::new(&[disk()], answers()).expect("fixture plan");
        let e = p.erased();
        assert!(e[0].starts_with("/dev/vda  40.0 GiB  QEMU HARDDISK  serial S1"));
        assert!(e[1].contains("/dev/vda1") && e[1].contains("ext4") && e[1].contains("\"data\""));
        let a = p.actions();
        assert!(a[0].contains("Erase all of /dev/vda"));
        assert!(a.iter().any(|x| x.contains("@snapshots")));
        assert!(a.iter().any(|x| x.contains("Limine")));
    }

    /// Audit IC-5: the steps write the hostname to `/etc/hosts`, link the
    /// time zone and run `useradd` with the user name, so no plan with an
    /// answer no check passed is confirmed, by either way: the typed path
    /// or the summary. A user name the live system's own `/etc/passwd`
    /// holds is refused too, before anything is written.
    #[test]
    fn unchecked_answers_are_never_confirmed() {
        let live = crate::fake::live();
        let live = live.path();
        let bad: [fn(&mut Answers); 5] = [
            |a| a.timezone = "../../../etc/shadow".into(),
            |a| a.hostname = "two words".into(),
            |a| a.username = "fwupd".into(),
            |a| a.username = "geoclue2".into(),
            |a| a.password = String::new(),
        ];
        for change in bad {
            let mut a = answers();
            change(&mut a);
            let p = Plan::new(&[disk()], a);
            assert!(p.is_ok(), "{p:?}");
            let Ok(p) = p else { return };
            let typed = p.clone().confirm("/dev/vda", live);
            assert!(matches!(typed, Err(Error::Answer(_))), "{typed:?}");
            let shown = p.clone().confirm_shown(&p, live);
            assert!(matches!(shown, Err(Error::Answer(_))), "{shown:?}");
        }
        // The same answers, checked: confirmed.
        let p = Plan::new(&[disk()], answers()).expect("fixture plan");
        assert!(p.clone().confirm("/dev/vda", live).is_ok());
        assert!(p.clone().confirm_shown(&p, live).is_ok());
    }

    #[test]
    fn only_the_exact_disk_path_confirms() {
        let p = Plan::new(&[disk()], answers()).expect("fixture plan");
        let live = crate::fake::live();
        for typed in ["", "vda", "/dev/vda ", "/dev/VDA", "yes"] {
            assert!(p.clone().confirm(typed, live.path()).is_err(), "{typed:?}");
        }
        assert!(p.confirm("/dev/vda", live.path()).is_ok());
    }

    /// ADR 0069: the summary's plan, and nothing else, is confirmed.
    #[test]
    fn only_the_plan_shown_confirms() {
        let shown = Plan::new(&[disk()], answers()).expect("fixture plan");
        let live = crate::fake::live();
        let live = live.path();
        assert!(shown.clone().confirm_shown(&shown, live).is_ok());
        let mut other = answers();
        other.hostname = "elsewhere".into();
        let changed = Plan::new(&[disk()], other).expect("fixture plan");
        assert!(changed.confirm_shown(&shown, live).is_err());
        let mut bigger = disk();
        bigger.size *= 2;
        let moved = Plan::new(&[bigger], answers()).expect("fixture plan");
        assert!(moved.confirm_shown(&shown, live).is_err());
    }

    /// Simurvan's installer speaks as Simurvan: no step or plan line it
    /// shows names Arch.
    #[test]
    fn nothing_the_installer_shows_names_arch() {
        let p = Plan::new(&[disk()], answers()).expect("fixture plan");
        for line in p.actions().iter().chain(p.warnings().iter()) {
            assert!(!line.contains("Arch"), "{line}");
        }
        for step in crate::steps::STEPS {
            assert!(!step.contains("Arch"), "{step}");
        }
    }

    #[test]
    fn a_refused_or_unknown_disk_cannot_be_planned() {
        let mut d = disk();
        d.refused = Some("the Simurvan ISO runs from this disk".into());
        assert!(
            matches!(Plan::new(&[d], answers()), Err(Error::Disk(e)) if e.contains("ISO runs"))
        );
        assert!(Plan::new(&[], answers()).is_err());
    }

    /// Audit IC-2: the plan says "nothing outside it is written", so an
    /// unfinished Simurvan partition in another gap is not the plan's to
    /// remove, and its number is not taken for the new partitions.
    #[test]
    fn a_leftover_outside_the_chosen_gap_is_not_in_the_plan() {
        let mut d = disk();
        d.path = "/dev/nvme0n1".into();
        d.parts = vec![];
        d.table = crate::disks::parse_table(
            crate::disks::tests::LEFTOVER_OUTSIDE_THE_GAP,
            "/dev/nvme0n1",
        )
        .ok();
        assert!(
            d.table.as_ref().is_some_and(|t| t.reclaim == [5]),
            "{:?}",
            d.table
        );
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: Install::Free,
            ..answers()
        };
        let p = Plan::new(&[d], a);
        assert!(p.is_ok(), "{p:?}");
        let Ok(p) = p else { return };
        assert!(matches!(p.target, Target::Free { .. }), "{:?}", p.target);
        let Target::Free {
            gap,
            reclaim,
            esp,
            root,
        } = &p.target
        else {
            return;
        };
        // The large gap between the NTFS partition and recovery, not the leftover's.
        assert_eq!((gap.start, gap.end), (914_524_160, 998_166_527));
        assert!(reclaim.is_empty(), "{reclaim:?}");
        assert_eq!((*esp, *root), (6, 7));
        let acts = p.actions();
        assert!(!acts.iter().any(|l| l.starts_with("Remove")), "{acts:?}");
    }

    #[test]
    fn a_free_space_plan_keeps_every_partition_and_says_so() {
        let mut d = disk();
        d.path = "/dev/nvme0n1".into();
        d.parts = vec![
            Part {
                path: "/dev/nvme0n1p1".into(),
                size: 100 << 20,
                fstype: Some("vfat".into()),
                label: None,
                mountpoints: vec![],
            },
            Part {
                path: "/dev/nvme0n1p3".into(),
                size: 400 << 30,
                fstype: Some("ntfs".into()),
                label: Some("OtherOS".into()),
                mountpoints: vec![],
            },
        ];
        d.table =
            crate::disks::parse_table(crate::disks::tests::DUAL_BOOT_TABLE, "/dev/nvme0n1").ok();
        let a = Answers {
            disk: "/dev/nvme0n1".into(),
            install: Install::Free,
            encrypt: true,
            fullname: "Saman Shirdel".into(),
            ..answers()
        };
        let p = Plan::new(&[d.clone()], a.clone());
        assert!(p.is_ok(), "{p:?}");
        let Ok(p) = p else { return };
        assert!(!p.erases());
        assert!(matches!(
            p.target,
            Target::Free {
                esp: 5,
                root: 6,
                ..
            }
        ));
        assert!(p.disk_heading().starts_with("Kept"));
        assert!(p.erased().iter().any(|l| l.contains("OtherOS")));
        let acts = p.actions();
        assert!(
            acts[0].contains("nothing outside it is written"),
            "{acts:?}"
        );
        assert!(
            acts.iter()
                .any(|l| l.starts_with("Partition 6") && l.contains("LUKS2"))
        );
        assert!(!acts.iter().any(|l| l.contains("Erase")));
        assert!(acts.iter().any(|l| l.contains("for Saman Shirdel")));
        // A disk without room: refused with the reason, nothing planned.
        d.table = None;
        assert!(matches!(Plan::new(&[d], a), Err(Error::Disk(e)) if e.contains("no room")));
    }
}
