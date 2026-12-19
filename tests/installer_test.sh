#!/usr/bin/env bash
# Unit tests for the installer's read-only and bookkeeping logic.
# Runs anywhere (no Arch needed): every check reads a fake root.
set -Euo pipefail

ROOT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
TMP=$(mktemp -d)
export TMP  # steps run in a process of their own (step_isolated)
trap 'rm -rf -- "$TMP"' EXIT

export NO_COLOR=1
export SIMURVAN_ROOT="$TMP/root"
export SIMURVAN_STATE_DIR="$TMP/state"
# shellcheck source=../installer/install.sh
source "$ROOT_DIR/installer/install.sh"
set +e  # the installer enables errexit; tests check statuses themselves
trap - ERR

PASS=0 FAIL=0
expect() { # expect <0|1> <description> <command...>
    local want=$1 desc=$2
    shift 2
    "$@" >/dev/null 2>&1
    local got=$?
    ((got != 0)) && got=1
    if ((got == want)); then
        PASS=$((PASS + 1))
    else
        FAIL=$((FAIL + 1))
        printf 'FAIL: %s (want %s, got %s)\n' "$desc" "$want" "$got"
    fi
}

mk_root() {
    rm -rf -- "$SIMURVAN_ROOT"
    mkdir -p "$SIMURVAN_ROOT/etc" "$SIMURVAN_ROOT/proc/self" "$SIMURVAN_ROOT/sys/firmware/efi"
    printf 'NAME="Arch Linux"\nID=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
    printf '/dev/sda2 / btrfs rw,subvol=/@ 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
}

# --- os ---
mk_root
expect 0 "arch passes" preflight_os
printf 'ID="otheros"\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "another system fails" preflight_os
printf 'ID=archderived\nID_LIKE=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "derivatives fail in the installer" preflight_os
printf 'NAME="Simurvan"\nID=simurvan\nID_LIKE=arch\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 0 "Arch named Simurvan by its package passes (a re-run resumes)" preflight_os
printf 'ID=simurvan\nID_LIKE=otherbase\n' >"$SIMURVAN_ROOT/etc/os-release"
expect 1 "simurvan not on arch fails" preflight_os
rm "$SIMURVAN_ROOT/etc/os-release"
expect 1 "missing os-release fails" preflight_os

# --- uefi ---
mk_root
expect 0 "uefi passes" preflight_uefi
rmdir "$SIMURVAN_ROOT/sys/firmware/efi"
expect 1 "bios fails" preflight_uefi

# --- root fs ---
mk_root
expect 0 "btrfs root passes" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / ext4 rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "ext4 root fails" preflight_root_fs
printf 'rootfs / rootfs rw 0 0\n/dev/sda2 / btrfs rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 0 "last / entry wins" preflight_root_fs
printf 'proc /proc proc rw 0 0\n' >"$SIMURVAN_ROOT/proc/self/mounts"
expect 1 "no / entry fails" preflight_root_fs

# --- network ---
# Packages come from pacman's mirrorlist, so the check asks those servers
# (core.db, the first thing pacman fetches), not archlinux.org's website:
# on 2026-12-06 archlinux.org failed TLS while the mirrors served, and the
# check refused an install that would have worked. A stand-in curl answers
# per host from $TMP/net-hosts ("host exit http_code").
netstub=$TMP/netstub
mkdir -p "$netstub" "$SIMURVAN_ROOT/etc/pacman.d"
cat >"$netstub/curl" <<'S'
#!/usr/bin/env bash
url=${!#}
echo "$url" >>"$TMP/net-asked"
host=${url#https://}; host=${host%%/*}
read -r _ rc code < <(grep "^$host " "$TMP/net-hosts" || echo "x 6 000")
case " $* " in *" -w "*) printf '%s' "$code" ;; esac
exit "$rc"
S
chmod +x "$netstub/curl"
net() { PATH="$netstub:$PATH" SIMURVAN_NET_RETRY_DELAY=0 preflight_network; }
# shellcheck disable=SC2016 # $repo and $arch are pacman's, written literally
printf '# comment\n#Server = https://off.example/$repo/os/$arch\nServer = https://dead.example/$repo/os/$arch\nServer = https://good.example/archlinux/$repo/os/$arch\n' \
    >"$SIMURVAN_ROOT/etc/pacman.d/mirrorlist"
printf 'archlinux.org 35 000\ndead.example 28 000\ngood.example 0 200\n' >"$TMP/net-hosts"
: >"$TMP/net-asked"
expect 0 "a mirror answers while archlinux.org is down: passes" net
expect 0 "the answering mirror was asked for core.db" grep -qx "https://good.example/archlinux/core/os/$(uname -m)/core.db" "$TMP/net-asked"
expect 1 "a commented-out Server is not asked" grep -q off.example "$TMP/net-asked"
printf 'archlinux.org 0 200\ndead.example 28 000\ngood.example 7 000\n' >"$TMP/net-hosts"
expect 1 "no mirror answers: fails, even with archlinux.org up" net
printf 'good.example 0 404\n' >"$TMP/net-hosts"
expect 1 "an HTTP error from the mirror is not an answer" net
rm "$SIMURVAN_ROOT/etc/pacman.d/mirrorlist"
printf 'archlinux.org 0 200\n' >"$TMP/net-hosts"
expect 0 "no mirrorlist: archlinux.org answering passes" net
printf 'archlinux.org 35 000\n' >"$TMP/net-hosts"
expect 1 "no mirrorlist and archlinux.org down: fails" net
SIMURVAN_OFFLINE=1 expect 0 "SIMURVAN_OFFLINE skips the check" net

# --- package list ---
pkg_line=$(read_packages | tr '\n' ' ')
expect 0 "package list has snapper" grep -q 'snapper ' <<<"$pkg_line"
expect 1 "package list has no comments" grep -q '#' <<<"$pkg_line"
# A list that ends in a comment (ADR 0224) still reads cleanly: the dry
# run on the installed system said FAIL for the packages step.
expect 0 "the package list reads with status 0 when it ends in a comment" read_packages
# SH-24: the ISO reads the list with Simurvan's own installer
# (simurvan-installer, install-core steps::package_list); archinstall is not
# on it, and the list's header must not send a reader looking for it.
expect 1 "SH-24: the package list's header names no archinstall" grep -qi archinstall "$ROOT_DIR/installer/packages/base.txt"

# --- step runner ---
# A step runs in a process of its own (step_isolated): it counts in a file.
runs() { [[ -f $TMP/runs ]] && wc -l <"$TMP/runs" || echo 0; }
count_step() { echo run >>"$TMP/runs"; }
failing_step() { return 1; }
DRY_RUN=0
run_step demo count_step "demo" >/dev/null
run_step demo count_step "demo" >/dev/null
expect 0 "a done step runs exactly once" test "$(runs)" -eq 1
expect 1 "a failing step reports failure" run_step bad failing_step "bad"
expect 1 "a failing step is not recorded" step_is_done bad
# A dry run runs the step (SH-L3: to show its commands), but every change
# a step makes goes through run, which then only prints it.
dry_step() { run touch "$TMP/dry-made"; }
DRY_RUN=1
run_step dry dry_step "dry" >"$TMP/dry-step.out"
expect 1 "dry run executes nothing" test -e "$TMP/dry-made"
expect 0 "dry run shows the command it would run" grep -qF "\$ touch $TMP/dry-made" "$TMP/dry-step.out"
expect 1 "dry run records nothing" step_is_done dry
expect 1 "a step that would fail fails the dry run" run_step dry-bad failing_step "dry-bad"
expect 1 "... and is not recorded" step_is_done dry-bad
DRY_RUN=0

# SH-H2: a step's first failing command ends it and fails it, wherever
# run_step is called from. bash ignores errexit in a function run as part
# of a condition, so `if ! "$fn"` ran on past a failure and recorded the
# step as done.
midway_step() { false; touch "$TMP/after-false"; }
expect 1 "SH-H2: a step that fails midway reports failure" run_step midway midway_step "midway"
expect 1 "SH-H2: ... is not recorded as done" step_is_done midway
expect 1 "SH-H2: ... and stops at the failing command" test -e "$TMP/after-false"
called_in_if() { if run_step midway2 midway_step "midway2"; then return 0; else return 1; fi; }
expect 1 "SH-H2: so from inside an if too" called_in_if
ran_on_or_recorded() { [[ -e $TMP/after-false ]] || step_is_done midway2; }
expect 1 "SH-H2: ... not recorded, not run on" ran_on_or_recorded
pipe_step() { false | cat; touch "$TMP/after-pipe"; }
expect 1 "SH-H2: a failing pipeline fails the step" run_step pipe pipe_step "pipe"
expect 1 "SH-H2: ... and stops there" test -e "$TMP/after-pipe"
uses_installer_step() { [[ -n $INSTALLER_DIR && $DRY_RUN == 0 ]] && log_dim "x" >/dev/null && run true; }
expect 0 "SH-H2: a step still sees the installer's functions and variables" run_step uses uses_installer_step "uses"

# SH-H2: snapper's @snapshots. When the top-level mount fails, the step
# fails and fstab gets no line for /.snapshots (one for a subvolume that
# cannot be mounted stops the next boot in emergency mode). Stand-ins for
# sudo, findmnt, snapper, btrfs and mount; fstab writes land in a file.
stubs=$TMP/stubs
mkdir -p "$stubs"
cat >"$stubs/sudo" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$STUB_LOG"
case "$1 $*" in
    "snapper "*list*) exit 1 ;;
    "mount "*subvolid=5*) [[ -n ${STUB_TOP_OK:-} ]] || exit 32 ;;
    "mount "*" /.snapshots") [[ -n ${STUB_MOUNT_OK:-} ]] || exit 32; touch "$STUB_LOG.mounted" ;;
    "mount "*) [[ -n ${STUB_MOUNT_OK:-} ]] || exit 32 ;;
    # The fstab write runs for real, on the stand-in root's /etc.
    "cp "* | "tee "* | "sync "* | "mv "* | "rm "*)
        a=("${@/#\/etc/$SIMURVAN_ROOT/etc}")
        exec "${a[@]}" ;;
esac
exit 0
S
cat >"$stubs/findmnt" <<'S'
#!/usr/bin/env bash
case "$*" in
    *FSROOT*/.snapshots*) [[ -e $STUB_LOG.mounted ]] && echo /@snapshots ;;
    *FSROOT*) echo /@ ;;
    *FSTYPE*) echo btrfs ;;
    *SOURCE*) echo /dev/vda2 ;;
    *UUID*) echo 1234-abcd ;;
esac
S
cat >"$stubs/mountpoint" <<'S'
#!/usr/bin/env bash
[[ -e $STUB_LOG.mounted ]]
S
chmod +x "$stubs"/*
snapper_step() {
    rm -f -- "$TMP/sudo.log" "$TMP/sudo.log.mounted" "$SIMURVAN_ROOT/etc/fstab"
    sed -i '/^snapper-config$/d' "$SIMURVAN_STATE_FILE" 2>/dev/null
    PATH="$stubs:$PATH" STUB_LOG="$TMP/sudo.log" STUB_MOUNT_OK=${1:-} \
        STUB_TOP_OK=${2:-} run_step snapper-config step_snapper_config "snapper"
}
expect 1 "SH-H2: snapper: the top-level mount fails: the step fails" snapper_step
expect 1 "SH-H2: ... is not recorded as done" step_is_done snapper-config
expect 1 "SH-H2: ... and fstab gets no /.snapshots line" grep -qs '/.snapshots' "$SIMURVAN_ROOT/etc/fstab"
expect 1 "SH-H2: snapper: @snapshots made but it does not mount: the step fails" snapper_step "" 1
expect 1 "SH-H2: ... and fstab gets no /.snapshots line" grep -qs '/.snapshots' "$SIMURVAN_ROOT/etc/fstab"
expect 0 "SH-H2: snapper: everything works: the step is done" snapper_step 1 1
expect 0 "SH-H2: ... mounted by the line fstab gets" grep -qx 'mount -t btrfs -o rw,noatime,subvol=/@snapshots -- UUID=1234-abcd /.snapshots' "$TMP/sudo.log"
expect 0 "SH-H2: ... and fstab has it, once" test "$(grep -c '/.snapshots' "$SIMURVAN_ROOT/etc/fstab")" = 1
expect 0 "SH-H2: ... recorded as done" step_is_done snapper-config

# SH-11: a re-run resumes the snapper step wherever the last run stopped.
# The config alone is not "done": the step makes each part only when it is
# missing (the config, the nested .snapshots snapper makes gone, @snapshots,
# its mount, its fstab line) and is done only when /.snapshots is the
# subvolume @snapshots. A stand-in machine in $SNAP: files say which parts
# exist (config, nested, held, mounted, other) and what fails (mount-fails;
# mount-lies: mount says yes and nothing is mounted).
snap=$TMP/snap
mkdir -p "$snap/bin"
cat >"$snap/bin/sudo" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$SNAP/sudo.log"
case "$1 $*" in
    "snapper "*" list"*) [[ -e $SNAP/config ]]; exit ;;
    "snapper "*create-config*) touch "$SNAP/config" "$SNAP/nested" ;;
    "btrfs "*"subvolume delete /.snapshots"*) [[ ! -e $SNAP/delete-fails ]] || exit 1; rm -f -- "$SNAP/nested" ;;
    "btrfs "*"subvolume create "*) [[ ! -e $SNAP/create-fails ]] || exit 1 ;;
    "sh "*) [[ ! -e $SNAP/held ]]; exit ;;
    "mount "*subvolid=5*) ;;
    # The trial mount, by the line fstab gets, somewhere else first.
    "mount "*subvol=/@snapshots*" /.snapshots") [[ ! -e $SNAP/mount-fails ]] || exit 32; [[ -e $SNAP/mount-lies ]] || touch "$SNAP/mounted" ;;
    "mount "*subvol=/@snapshots*) [[ ! -e $SNAP/trial-fails ]] || exit 32 ;;
    "umount umount -- /.snapshots") rm -f -- "$SNAP/mounted" ;;
    # The fstab write runs for real, on the stand-in root's /etc.
    "mv "*) [[ ! -e $SNAP/rename-fails ]] || exit 1
        a=("${@/#\/etc/$SIMURVAN_ROOT/etc}"); exec "${a[@]}" ;;
    "cp "* | "tee "* | "sync "* | "rm "* | "sed "*)
        a=("${@/#\/etc/$SIMURVAN_ROOT/etc}"); exec "${a[@]}" ;;
esac
exit 0
S
cat >"$snap/bin/findmnt" <<'S'
#!/usr/bin/env bash
case "$*" in
    *FSROOT*/.snapshots*)
        if [[ -e $SNAP/other ]]; then echo /@other
        elif [[ -e $SNAP/mounted ]]; then echo /@snapshots
        else exit 1; fi ;;
    *FSROOT*) echo /@ ;;
    *FSTYPE*) echo btrfs ;;
    *SOURCE*) echo /dev/vda2 ;;
    *UUID*) echo 1234-abcd ;;
esac
S
cat >"$snap/bin/mountpoint" <<'S'
#!/usr/bin/env bash
[[ -e $SNAP/mounted || -e $SNAP/other ]]
S
cat >"$snap/bin/stat" <<'S'
#!/usr/bin/env bash
# stat -c %i /.snapshots: 256 is the root of a subvolume on btrfs.
[[ ${!#} == /.snapshots ]] || exec /usr/bin/stat "$@"
if [[ -e $SNAP/nested ]]; then echo 256; elif [[ -e $SNAP/dir ]]; then echo 4242; else exit 1; fi
S
chmod +x "$snap/bin"/*
# snap_machine PARTS...: a fresh stand-in machine with these parts.
snap_machine() {
    rm -f -- "$snap"/{config,nested,held,mounted,other,mount-fails,mount-lies,trial-fails,rename-fails,delete-fails,create-fails,dir,sudo.log} "$SIMURVAN_ROOT"/etc/{fstab,fstab.simurvan-bak,.fstab.simurvan-new}
    local p
    for p; do touch "$snap/$p"; done
    sed -i '/^snapper-config$/d' "$SIMURVAN_STATE_FILE" 2>/dev/null
    return 0
}
snap_step() {
    PATH="$snap/bin:$PATH" SNAP=$snap run_step snapper-config step_snapper_config "snapper"
}
asked() { grep -qF -- "$1" "$snap/sudo.log"; }
fstab_lines() { grep -c '/.snapshots' "$SIMURVAN_ROOT/etc/fstab" 2>/dev/null || true; }

# The first run made the config and @snapshots, then the mount failed:
# before, the re-run saw the config, warned and recorded the step as done.
snap_machine config dir mount-fails
expect 1 "SH-11: re-run, the config exists but /.snapshots does not mount: the step fails" snap_step
expect 1 "SH-11: ... is not recorded as done" step_is_done snapper-config
expect 0 "SH-11: ... it tried the mount" asked 'mount -t btrfs -o rw,noatime,subvol=/@snapshots -- UUID=1234-abcd /.snapshots'
expect 1 "SH-11: ... fstab gets no line for a subvolume that did not mount" test -s "$SIMURVAN_ROOT/etc/fstab"
snap_machine config dir
expect 0 "SH-11: re-run, the config exists, @snapshots not mounted: the step finishes it" snap_step
expect 0 "SH-11: ... mounts it" test -e "$snap/mounted"
expect 0 "SH-11: ... adds its fstab line" test "$(fstab_lines)" = 1
expect 1 "SH-11: ... and makes no second config" asked 'create-config'
expect 0 "SH-11: ... recorded as done" step_is_done snapper-config
snap_machine config dir mount-lies
expect 1 "SH-11: the mount says it worked but /.snapshots is not @snapshots: the step fails" snap_step
expect 1 "SH-11: ... and fstab gets no line" test -s "$SIMURVAN_ROOT/etc/fstab"
# RX-IN-10: btrfs cannot create @snapshots: the step fails, and the top
# level it mounted for that is unmounted again, not left until the reboot.
snap_machine config create-fails
expect 1 "RX-IN-10: @snapshots cannot be created: the step fails" snap_step
expect 0 "RX-IN-10: ... it tried" asked 'btrfs subvolume create'
expect 0 "RX-IN-10: ... after mounting the top level" asked 'mount -t btrfs -o subvolid=5 -- /dev/vda2 '
expect 0 "RX-IN-10: ... it unmounted it again" asked 'umount -- '
expect 1 "RX-IN-10: ... no fstab line" test -s "$SIMURVAN_ROOT/etc/fstab"
# Stopped right after create-config: the nested .snapshots is still in @.
snap_machine config nested
expect 0 "SH-11: re-run after create-config alone: the step finishes" snap_step
expect 0 "SH-11: ... deletes the empty nested .snapshots snapper made" asked 'btrfs subvolume delete /.snapshots'
expect 0 "SH-11: ... and mounts @snapshots there" test -e "$snap/mounted"
# Everything is in place: nothing is made again.
snap_machine config mounted
printf 'UUID=1234-abcd\t/.snapshots\tbtrfs\trw,noatime,subvol=/@snapshots\t0 0\n' >"$SIMURVAN_ROOT/etc/fstab"
expect 0 "SH-11: all in place: the step is done" snap_step
expect 1 "SH-11: ... with no new config" asked 'create-config'
expect 1 "SH-11: ... no delete" asked 'subvolume delete'
expect 1 "SH-11: ... no mount" asked 'mount '
expect 1 "SH-11: ... and fstab, which has the line, is not written" asked 'tee '
# A commented-out line is not a line: fstab still needs the real one.
snap_machine config mounted
printf '# UUID=1234-abcd\t/.snapshots\tbtrfs\trw,noatime,subvol=/@snapshots\t0 0\n' >"$SIMURVAN_ROOT/etc/fstab"
expect 0 "SH-H3: fstab holds only a commented /.snapshots line: the step is done" snap_step
expect 0 "SH-H3: ... and the real line is added" test "$(fstab_lines)" = 2
# Review of the install path: an fstab line for /.snapshots that mounts
# something other than @snapshots (here the nested .snapshots the step
# deletes) is not kept: left, the next boot would mount a subvolume that is
# gone and stop in emergency mode. It is commented out, with why, before
# anything is deleted, and the step's own line is added.
active_snapshot_lines() { awk '$1 !~ /^#/ && $2 == "/.snapshots"' "$SIMURVAN_ROOT/etc/fstab" 2>/dev/null; }
snap_machine config nested
printf 'UUID=1234-abcd\t/\tbtrfs\trw,subvol=/@\t0 0\nUUID=1234-abcd\t/.snapshots\tbtrfs\trw,noatime,subvol=/@/.snapshots\t0 0\n' >"$SIMURVAN_ROOT/etc/fstab"
expect 0 "fstab names the old nested .snapshots: the step is done" snap_step
expect 0 "... it deleted the nested .snapshots" asked 'btrfs subvolume delete /.snapshots'
expect 0 "... the old line no longer mounts anything" test "$(active_snapshot_lines | grep -c '@/.snapshots')" = 0
expect 0 "... it is kept as a comment that says why" grep -q '^# simurvan: .*subvol=/@/.snapshots' "$SIMURVAN_ROOT/etc/fstab"
expect 0 "... one line mounts /.snapshots: @snapshots" test "$(active_snapshot_lines)" = "UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0"
expect 0 "... the other lines are untouched" grep -qx 'UUID=1234-abcd	/	btrfs	rw,subvol=/@	0 0' "$SIMURVAN_ROOT/etc/fstab"
expect 0 "... the delete came after @snapshots mounted once by that line" test "$(grep -n -m1 -E 'subvol=/@snapshots -- UUID=1234-abcd /[^.]' "$snap/sudo.log" | cut -d: -f1)" -lt "$(grep -n -m1 'subvolume delete' "$snap/sudo.log" | cut -d: -f1)"
expect 0 "... fstab was replaced, in one rename, after that mount" test "$(grep -n 'mv -f -T -- /etc/.fstab.simurvan-new /etc/fstab' "$snap/sudo.log" | cut -d: -f1)" -gt "$(grep -n -m1 -E 'subvol=/@snapshots -- UUID=1234-abcd /[^.]' "$snap/sudo.log" | cut -d: -f1)"
expect 0 "... and before the delete: fstab never names a subvolume that is gone" test "$(grep -n 'mv -f -T -- /etc/.fstab.simurvan-new /etc/fstab' "$snap/sudo.log" | cut -d: -f1)" -lt "$(grep -n -m1 'subvolume delete' "$snap/sudo.log" | cut -d: -f1)"
expect 0 "... the fstab before it is kept" grep -q 'subvol=/@/.snapshots' "$SIMURVAN_ROOT/etc/fstab.simurvan-bak"
expect 1 "... no temp file is left" test -e "$SIMURVAN_ROOT/etc/.fstab.simurvan-new"
# A line by subvolid alone becomes, once the ids are dropped, the top level:
# not @snapshots either.
snap_machine config mounted
printf 'UUID=1234-abcd\t/.snapshots\tbtrfs\trw,subvolid=262\t0 0\n' >"$SIMURVAN_ROOT/etc/fstab"
expect 0 "fstab mounts /.snapshots by id alone: the step is done" snap_step
expect 0 "... with @snapshots' own line instead" test "$(active_snapshot_lines)" = "UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0"
# The step's own line, written without the slash, stays as it is.
snap_machine config mounted
printf 'UUID=1234-ABCD\t/.snapshots\tbtrfs\tnoatime,subvol=@snapshots\t0 0\n' >"$SIMURVAN_ROOT/etc/fstab"
expect 0 "fstab mounts @snapshots already: the step is done" snap_step
expect 1 "... and changes no line" asked 'mv '
expect 1 "... nor adds one" asked 'tee '
# Snapshots taken in a nested .snapshots inside @ (a config made by hand):
# never deleted; the step fails and says why.
snap_machine config nested held
expect 1 "SH-11: a nested .snapshots that holds snapshots: the step fails" snap_step
expect 1 "SH-11: ... and deletes nothing" asked 'subvolume delete'
# Something else is mounted at /.snapshots: never mounted over.
snap_machine config other
expect 1 "SH-11: another subvolume at /.snapshots: the step fails" snap_step
expect 1 "SH-11: ... and mounts nothing over it" asked 'mount '

# Review of #285: /etc/fstab changes only once the step can finish. A step
# that refuses or fails anywhere leaves it byte for byte as it was, with no
# temp file beside it; one that finishes replaces only the line that
# conflicts, keeps every comment and other line, and a second run changes
# nothing.
fstab_before=$TMP/fstab.before
conflicting_fstab() {
    printf '%s\n' '# /etc/fstab: static file system information.' '' \
        'UUID=1234-abcd	/	btrfs	rw,noatime,subvol=/@	0 0' \
        '# the old snapshots, as snapper left them' \
        'UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@/.snapshots	0 0' \
        'UUID=5678-EF01	/boot	vfat	rw,fmask=0077,dmask=0077	0 2' >"$SIMURVAN_ROOT/etc/fstab"
    cp -p -- "$SIMURVAN_ROOT/etc/fstab" "$fstab_before"
}
fstab_unchanged() {
    cmp -s -- "$fstab_before" "$SIMURVAN_ROOT/etc/fstab" &&
        [[ ! -e $SIMURVAN_ROOT/etc/.fstab.simurvan-new ]]
}
snap_machine config nested held
conflicting_fstab
expect 1 "#285: a nested .snapshots that holds snapshots: the step refuses" snap_step
expect 0 "#285: ... and fstab is byte for byte as it was" fstab_unchanged
expect 1 "#285: ... nothing was mounted" asked 'mount '
snap_machine config nested trial-fails
conflicting_fstab
expect 1 "#285: @snapshots does not mount by the fstab line: the step fails" snap_step
expect 0 "#285: ... fstab is as it was" fstab_unchanged
expect 1 "#285: ... and the nested .snapshots is not deleted" asked 'subvolume delete'
# The nested .snapshots cannot be deleted: fstab goes back as it was, and
# still names it, and it is still there.
snap_machine config nested delete-fails
conflicting_fstab
expect 1 "#285: the nested .snapshots cannot be deleted: the step fails" snap_step
expect 0 "#285: ... fstab is back as it was" fstab_unchanged
expect 0 "#285: ... and what it names is still there" test -e "$snap/nested"
# The mount at /.snapshots fails after the delete (round 2 of the review):
# the old fstab named the nested .snapshots, which is gone, so it does not
# come back; the new one, whose line mounted, stays. Without such a line
# the old fstab comes back byte for byte.
names_nested() { awk '$1 !~ /^#/ && $4 ~ /@\/\.snapshots/' "$SIMURVAN_ROOT/etc/fstab" | grep -q .; }
for fails in mount-fails mount-lies; do
    snap_machine config nested "$fails"
    conflicting_fstab
    expect 1 "#285: $fails at /.snapshots after the delete: the step fails" snap_step
    expect 1 "#285: ... the nested .snapshots is gone" test -e "$snap/nested"
    expect 1 "#285: ... and fstab no longer names it" names_nested
    expect 0 "#285: ... it names @snapshots" test "$(active_snapshot_lines)" = "UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0"
    expect 0 "#285: ... the old one kept beside it" cmp -s -- "$fstab_before" "$SIMURVAN_ROOT/etc/fstab.simurvan-bak"
    rm -f -- "$snap/$fails"
    sed -i '/^snapper-config$/d' "$SIMURVAN_STATE_FILE"
    expect 0 "#285: ... and a re-run finishes the step" snap_step
    expect 0 "#285: ... with @snapshots mounted" test -e "$snap/mounted"
    snap_machine config nested "$fails"
    printf '%s\n' '# no /.snapshots line yet' 'UUID=1234-abcd	/	btrfs	rw,noatime,subvol=/@	0 0' >"$SIMURVAN_ROOT/etc/fstab"
    cp -p -- "$SIMURVAN_ROOT/etc/fstab" "$fstab_before"
    expect 1 "#285: $fails, fstab with no old line: the step fails" snap_step
    expect 0 "#285: ... and fstab is back byte for byte" fstab_unchanged
done
snap_machine config nested rename-fails
conflicting_fstab
expect 1 "#285: the new fstab cannot be renamed into place: the step fails" snap_step
expect 0 "#285: ... fstab is as it was, and the new file is removed" fstab_unchanged
expect 1 "#285: ... and /.snapshots is not left mounted" test -e "$snap/mounted"
snap_machine config nested
conflicting_fstab
expect 0 "#285: everything works: the step is done" snap_step
fstab_want() {
    printf '%s\n' '# /etc/fstab: static file system information.' '' \
        'UUID=1234-abcd	/	btrfs	rw,noatime,subvol=/@	0 0' \
        '# the old snapshots, as snapper left them' \
        '# simurvan: replaced, not @snapshots: UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@/.snapshots	0 0' \
        'UUID=5678-EF01	/boot	vfat	rw,fmask=0077,dmask=0077	0 2' \
        'UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0'
}
expect 0 "#285: ... only the conflicting line changed, the rest kept, the step's line added" cmp -s -- <(fstab_want) "$SIMURVAN_ROOT/etc/fstab"
expect 0 "#285: ... the old fstab kept beside it" cmp -s -- "$fstab_before" "$SIMURVAN_ROOT/etc/fstab.simurvan-bak"
cp -p -- "$SIMURVAN_ROOT/etc/fstab" "$fstab_before"
rm -f -- "$snap/sudo.log" "$snap/nested"
sed -i '/^snapper-config$/d' "$SIMURVAN_STATE_FILE"
expect 0 "#285: a second run is done too" snap_step
expect 0 "#285: ... and changes nothing in fstab" fstab_unchanged
expect 1 "#285: ... writes nothing" asked 'mv '
expect 1 "#285: ... and mounts nothing" asked 'mount '

# SH-24: the packages the simurvan and keyring steps build go into a
# scratch directory of their own, removed once they are installed (before,
# every run left one behind in $TMPDIR). The build runs as root, so root
# removes it. Stand-ins: pacman says neither package is installed, sudo
# runs only rm for real.
pk=$TMP/pk
mkdir -p "$pk/bin" "$pk/tmp"
cat >"$pk/bin/sudo" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$PK/sudo.log"
case $1 in
    rm) exec "$@" ;;
    */build-packages.sh) touch "$2/simurvan-1-1-x86_64.pkg.tar.zst" "$2/simurvan-keyring-1-1-any.pkg.tar.zst" ;;
esac
exit 0
S
printf '#!/bin/sh\nexit 1\n' >"$pk/bin/pacman"
chmod +x "$pk/bin"/*
pk_step() {
    rm -rf -- "$pk/tmp" "$pk/sudo.log"
    mkdir -p "$pk/tmp"
    sed -i "/^$1\$/d" "$SIMURVAN_STATE_FILE" 2>/dev/null
    PATH="$pk/bin:$PATH" PK=$pk TMPDIR=$pk/tmp run_step "$1" "$2" "$1"
}
scratch_left() { [[ -n $(ls -A "$pk/tmp") ]]; }
expect 0 "SH-24: the simurvan step installs what it built" pk_step simurvan step_simurvan
expect 0 "SH-24: ... from its scratch directory" grep -qE "^pacman -U --noconfirm $pk/tmp/[^ ]+/simurvan-" "$pk/sudo.log"
expect 1 "SH-24: ... and leaves no scratch directory behind" scratch_left
# ADR 0221: fwupd's settings and the LVFS remote (off) into place, its
# refresh timer and passim masked, neither enabled.
expect 0 "ADR 0221: the simurvan step puts fwupd's settings in place" grep -qxF "install -m 0640 /usr/share/simurvan/fwupd/fwupd.conf /etc/fwupd/fwupd.conf" "$pk/sudo.log"
expect 0 "ADR 0221: ... and the LVFS remote, off" grep -qxF "install -m 0644 /usr/share/simurvan/fwupd/lvfs.conf /etc/fwupd/remotes.d/lvfs.conf" "$pk/sudo.log"
expect 0 "ADR 0221: ... masks fwupd-refresh.timer and passim" grep -qxF "systemctl mask fwupd-refresh.timer passim.service" "$pk/sudo.log"
expect 1 "ADR 0221: ... and enables neither" grep -qE "enable.*(fwupd-refresh|passim)" "$pk/sudo.log"
expect 0 "SH-24: the keyring step installs what it built" pk_step repo step_repo
expect 0 "SH-24: ... from its scratch directory" grep -qE "^pacman -U --noconfirm $pk/tmp/[^ ]+/simurvan-keyring-" "$pk/sudo.log"
expect 1 "SH-24: ... and leaves no scratch directory behind" scratch_left
DRY_RUN=1
pk_step simurvan step_simurvan >"$pk/dry.out" 2>&1
DRY_RUN=0
expect 0 "SH-24: a dry run shows the removal" grep -qF '$ sudo rm -rf -- ' "$pk/dry.out"
expect 1 "SH-24: ... and makes no scratch directory" scratch_left

# SH-L3: `install.sh --dry-run` shows every command each step would run,
# changes nothing, records nothing, and never asks for a password: sudo
# is only ever asked a question there with -n. Stand-ins for a machine with
# the @ layout, no snapper config yet, and no simurvan package; the
# preflight passes.
dry=$TMP/dry
mkdir -p "$dry/bin"
cat >"$dry/bin/sudo" <<'S'
#!/usr/bin/env bash
echo "$*" >>"$DRY/sudo.log"
[[ $1 == -n ]] && shift
case $* in *"snapper -c root list"*) exit 1 ;; esac
exit 0
S
cat >"$dry/bin/findmnt" <<'S'
#!/usr/bin/env bash
case "$*" in
    *FSROOT*/.snapshots*) echo "" ;;
    *FSROOT*) echo /@ ;;
    *FSTYPE*) echo btrfs ;;
    *SOURCE*) echo /dev/vda2 ;;
    *UUID*) echo 1234-abcd ;;
esac
S
printf '#!/bin/sh\nexit 1\n' >"$dry/bin/mountpoint"
printf '#!/bin/sh\nexit 1\n' >"$dry/bin/pacman"
printf '#!/bin/sh\nexit 0\n' >"$dry/bin/snapper"
chmod +x "$dry/bin"/*
dry_run() {
    (
        preflight_all() { log_ok "all preflight checks passed"; }
        export DRY="$dry" PATH="$dry/bin:$PATH" SIMURVAN_STATE_DIR="$dry/state"
        SIMURVAN_STATE_FILE="$dry/state/install.done"
        set -e
        main --dry-run
    ) >"$dry/out" 2>&1
}
# A machine with no /.snapshots line yet (the steps above left one).
rm -f -- "$SIMURVAN_ROOT/etc/fstab"
expect 0 "SH-L3: install.sh --dry-run ends 0" dry_run
shows() { grep -qF -- "$1" "$dry/out"; }
# Seven steps since SH-10 added `snapshot` (changed expected value: 6).
expect 0 "SH-L3: it lists every step" test "$(grep -c '^==> would run: ' "$dry/out")" = 7
expect 0 "SH-L3: and shows the base packages it would install" shows '$ sudo pacman -S --needed --noconfirm'
expect 0 "SH-L3: snapper's config it would make" shows '$ sudo snapper -c root create-config /'
expect 0 "SH-L3: @snapshots, and the fstab line" shows '$ write /etc/fstab: UUID=1234-abcd	/.snapshots	btrfs	rw,noatime,subvol=/@snapshots	0 0'
expect 0 "SH-L3: the simurvan package it would build" shows 'packaging/build-packages.sh'
expect 0 "SH-L3: and the repository it would add" shows 'packaging/pacman-repo.sh /etc/pacman.conf'
expect 1 "SH-L3: nothing recorded as done" test -e "$dry/state/install.done"
expect 1 "SH-L3: the dry run says FAIL nowhere" grep -q 'FAIL' "$dry/out"
# The ISO end-to-end dry run copies the installer onto the installed
# system; install.sh also reads system/usr/share/simurvan/baseline.conf
# (ADR 0222), so that file goes with it.
expect 0 "e2e: the ISO job serves baseline.conf beside the installer" \
    grep -qF 'system/usr/share/simurvan/baseline.conf' "$ROOT_DIR/tests/e2e/iso-x86_64.sh"
# shellcheck disable=SC2016 # the guest's own line, $d unexpanded
expect 0 "e2e: the guest copies it next to the installer for the dry run" \
    grep -qF 'cp -r /root/e2e/installer /root/e2e/system "$d/"' "$ROOT_DIR/tests/e2e/iso-guest.sh"

# SH-10: the repository and Simurvan's dated snapshot come before every
# package (installing from today's mirrors first left the machine newer
# than its repositories, and Simurvan's own builds never installed), and
# the snapshot step moves everything to that date in use-snapshot.sh's
# order.
steps_in_order() {
    local got
    got=$(sed -n 's/^==> would run: \([a-z-]*\):.*/\1/p' "$dry/out" | paste -sd' ')
    [[ $got == "$1" ]] || { printf 'steps: %s\n' "$got" >&2; return 1; }
}
expect 0 "SH-10: repo and snapshot run before the packages" \
    steps_in_order "pre-snapshot repo snapshot packages snapper-config simurvan post-snapshot"
commands_in_order() { # commands_in_order <fixed string>...: each shown, in this order
    local line=0 at shown
    for shown in "$@"; do
        at=$(grep -nF -- "$shown" "$dry/out" | awk -F: -v after="$line" '$1 > after { print $1; exit }')
        [[ -n $at ]] || { printf 'missing after line %s: %s\n' "$line" "$shown" >&2; return 1; }
        line=$at
    done
}
expect 0 "SH-10: the snapshot step builds simurvan-snapshot, re-points the repositories, then syncs, fetches and moves every package (-uu)" \
    commands_in_order "would run: snapshot" "--only simurvan-snapshot" \
    "simurvan-snapshot-*.pkg.tar.*" \
    "packaging/pacman-repo.sh /etc/pacman.conf" '$ sudo pacman -Syy --noconfirm' \
    "packaging/pacman-fetch.sh -uu" '$ sudo pacman -Suu --noconfirm' \
    "would run: packages" '$ sudo pacman -S --needed --noconfirm'
# An install made before the step resumes with it alone.
old_install() {
    mkdir -p "$dry/state"
    printf '%s\n' pre-snapshot packages snapper-config simurvan repo post-snapshot >"$dry/state/install.done"
    dry_run
    local rc=$?
    rm -rf -- "$dry/state"
    return "$rc"
}
expect 0 "SH-10: an install made before the step runs again" old_install
expect 0 "SH-10: ... and gets the snapshot step, and only it" steps_in_order "snapshot"
expect 1 "SH-L3: sudo never asked for a password (only -n questions)" grep -qv '^-n ' "$dry/sudo.log"

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
