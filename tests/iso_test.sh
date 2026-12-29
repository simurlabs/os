#!/usr/bin/env bash
# Tests for the ISO scripts that run anywhere (no Arch, no root needed).
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
INSTALL="$ROOT/iso/profile/airootfs/usr/local/bin/simurvan-install"
PASS=0 FAIL=0

expect() { # expect <status> <name> <cmd...>
    local want=$1 name=$2 got
    shift 2
    "$@" >/dev/null 2>&1
    got=$?
    if ((got == want)); then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s: want %d, got %d\n' "$name" "$want" "$got"
    fi
}

expect 0 "install --help" bash "$INSTALL" --help
expect 0 "the help names the guided and unattended installs" bash -c "bash '$INSTALL' --help | grep -q -- '--answers FILE' && bash '$INSTALL' --help | grep -q 'terminal interface'"
if ((EUID != 0)); then
    expect 1 "install refuses without root" bash "$INSTALL" --answers /nonexistent
fi
expect 1 "nothing the wrapper says names Arch" grep -E '^[^#]*(say|die) .*Arch' "$INSTALL"
expect 0 "the wrapper hands over to simurvan-installer" grep -q 'exec /usr/local/bin/simurvan-installer "\$@"' "$INSTALL"
# The offline ISO never checks download servers: only --has-image's 1 (an
# ISO built without the image) goes on to the network check; 2 (the medium
# not found again after copytoram) stops with what to do.
expect 0 "only an ISO without the image checks the download servers" awk '
    /--has-image \|\| has_image=\$\?/ { asked = NR }
    /^    0\) exec \/usr\/local\/bin\/simurvan-installer/ && asked { offline = NR }
    /^    1\) ;;/ && offline { online = NR }
    /^    \*\) die / && online { stops = NR }
    /download servers/ { servers = NR }
    END { exit !(asked && offline && online && stops && servers > stops) }' "$INSTALL"
# What the live system's motd says the installer does is what it does
# (audit RX-IN-7): the guided install confirms its summary twice (ADR
# 0069; only an answers file repeats the disk's path), and Wi-Fi is the
# installer's W on its first screen.
MOTD=$ROOT/iso/profile/airootfs/etc/motd
expect 1 "the motd does not ask to type the disk's path" grep -qi 'type its path' "$MOTD"
expect 0 "the motd says the summary is confirmed twice" grep -q 'confirm its' "$MOTD"
expect 0 "... as the installer's summary does: Enter on its second question" grep -q '(Some(1), KeyCode::Enter) => return self.confirm(),' "$ROOT/crates/simurvan-installer/src/tui.rs"
expect 0 "the motd sends Wi-Fi to the installer's W" grep -q 'for Wi-Fi, press W' "$MOTD"
expect 0 "... which Welcome answers" grep -q "KeyCode::Char('w' | 'W') => {" "$ROOT/crates/simurvan-installer/src/tui.rs"
expect 1 "neither the motd nor the first-install guide sends Wi-Fi to iwctl" grep -q 'iwctl' "$MOTD" "$ROOT/docs/FIRST-INSTALL.md"
expect 0 "the initramfs keeps the medium it found, by path, number and ISO file, for the live system" \
    grep -qF "printf '%s\\n%s\\n%s\\n' \"\$archisodevice\" \"\${number##* }\" \"\$_sm_file\" >\"\$record\"" "$ROOT/iso/profile/airootfs/etc/initcpio/hooks/simurvan-medium"

tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
workspace_parent=$tmp/workspace-parent
workspace=$workspace_parent/build
mkdir -m 1777 -- "$workspace_parent"
expect 0 "ISO workspace can be created under a trusted sticky parent" root_image_work_create "$workspace"
expect 0 "ISO workspace is private" test "$(stat -c '%a' -- "$workspace")" = 700
touch -- "$workspace/stale"
expect 0 "the builder can recreate its own workspace" root_image_work_create "$workspace"
expect 1 "recreating the workspace removes old build files" test -e "$workspace/stale"
chmod 0777 -- "$workspace"
expect 1 "a writable workspace is refused" root_image_work_create "$workspace"
chmod 0777 -- "$workspace_parent"
expect 1 "a writable ancestor is refused" root_image_work_create "$workspace_parent/absent"
chmod 1777 -- "$workspace_parent"
ln -s -- "$workspace" "$workspace_parent/link"
expect 1 "a workspace symlink is refused" root_image_work_create "$workspace_parent/link"
expect 1 "an ancestor symlink is refused" root_image_work_create "$workspace_parent/link/absent"

# packaging/pacman-repo.sh: the [simurvan] section the ISO installer and
# install.sh add to the new system's pacman.conf.
REPOSH="$ROOT/packaging/pacman-repo.sh"
export SIMURVAN_REPO_LOCAL_CONF=/nonexistent  # this machine's own choices must not leak into the test
export SIMURVAN_MACHINE=x86_64  # "Architecture = auto" means x86_64 here, whatever runs the test
export SIMURVAN_PACMAN_LOCAL=/nonexistent  # no package of [simurvan-nonfree] installed (ADR 0043), whatever runs the test
pc="$tmp/pacman.conf"
printf '[options]\nArchitecture = auto\n\n#[core-testing]\n#Include = /etc/pacman.d/mirrorlist\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n' >"$pc"
chmod 640 "$pc"
expect 0 "pacman-repo adds the section" bash "$REPOSH" "$pc"
first_repo() { awk '/^[[:space:]]*\[[^]]+\][[:space:]]*$/ && !/^[[:space:]]*\[options\]/ { print; exit }' "$1"; }
expect 0 "it is the first repository" test "$(first_repo "$pc")" = "[simurvan]"
expect 0 "signatures required" grep -qx 'SigLevel = Required DatabaseRequired' "$pc"
expect 0 "it points at the channel in repo.conf" grep -qx "Server = $(. "$ROOT/packaging/repo.conf"; printf '%s/%s' "$REPO_URL" "$REPO_CHANNEL")" "$pc"
expect 0 "Arch repositories kept" grep -qx '\[extra\]' "$pc"
expect 0 "the file mode is kept" test "$(stat -c %a "$pc")" = 640
cp "$pc" "$tmp/pacman.conf.once"
expect 0 "a second run succeeds" bash "$REPOSH" "$pc"
expect 0 "and changes nothing" cmp -s "$pc" "$tmp/pacman.conf.once"
expect 0 "no temp file left" test -z "$(find "$tmp" -maxdepth 1 -name 'pacman.conf.simurvan.*')"
printf '[options]\n\n[core-testing]\nInclude = x\n\n[core]\nInclude = x\n' >"$tmp/pt.conf"
bash "$REPOSH" "$tmp/pt.conf" >/dev/null 2>&1
expect 0 "in front of enabled testing repositories too" test "$(first_repo "$tmp/pt.conf")" = "[simurvan]"
printf '[options]\n' >"$tmp/nocore.conf"
expect 1 "refuses a pacman.conf without [core]" bash "$REPOSH" "$tmp/nocore.conf"
expect 0 "and leaves it alone" test "$(cat "$tmp/nocore.conf")" = "[options]"
bash "$REPOSH" --channel stable "$pc" >/dev/null
expect 0 "a channel change rewrites the section" grep -q '^Server = .*/stable$' "$pc"
expect 0 "and keeps one [simurvan]" test "$(grep -c '^\[simurvan\]$' "$pc")" = 1
expect 1 "with no testing server left" grep -q '^Server = .*/testing$' "$pc"
expect 0 "and still first" test "$(first_repo "$pc")" = "[simurvan]"
# A hand-written [simurvan] section is replaced by the marked one.
printf '[options]\n\n[simurvan]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]\nInclude = x\n' >"$tmp/old.conf"
bash "$REPOSH" "$tmp/old.conf" >/dev/null
expect 0 "a hand-written section is replaced" grep -q '^# BEGIN simurvan repository' "$tmp/old.conf"
expect 0 "only once" test "$(grep -c '^\[simurvan\]$' "$tmp/old.conf")" = 1
expect 1 "with its old server gone" grep -q 'example.invalid' "$tmp/old.conf"
# Arch's repositories follow the dated snapshot only while its list exists.
mkdir -p "$tmp/root/etc/pacman.d"
printf '[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[extra]\nInclude = /etc/pacman.d/mirrorlist\n\n#[multilib]\n#Include = /etc/pacman.d/mirrorlist\n\n[mine]\nInclude = /etc/pacman.d/mirrorlist\n' >"$tmp/root/etc/pacman.conf"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 1 "no snapshot list: Arch stays on the mirrorlist" grep -q 'simurvan-archive' "$tmp/root/etc/pacman.conf"
# shellcheck disable=SC2016  # $repo and $arch are pacman's
printf 'Server = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch\n' >"$tmp/root/etc/pacman.d/simurvan-archive"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 0 "with the list, [core], [extra] and [multilib] read the snapshot" test "$(grep -c '^Include = /etc/pacman.d/simurvan-archive$' "$tmp/root/etc/pacman.conf")" = 3
# ADR 0240: pacman's commented [multilib] is switched on, at the snapshot
# like [core] and [extra].
expect 0 "a commented [multilib] is switched on" grep -qx '\[multilib\]' "$tmp/root/etc/pacman.conf"
expect 0 "and reads the snapshot too" bash -c "sed -n '/^\[multilib\]/,/^\$/p' '$tmp/root/etc/pacman.conf' | grep -qx 'Include = /etc/pacman.d/simurvan-archive'"
expect 1 "nothing of it is left commented" grep -qE '^#[[:space:]]*\[multilib\]|^#Include' "$tmp/root/etc/pacman.conf"
expect 0 "other repositories are left alone" bash -c "sed -n '/^\[mine\]/,\$p' '$tmp/root/etc/pacman.conf' | grep -qx 'Include = /etc/pacman.d/mirrorlist'"
rm "$tmp/root/etc/pacman.d/simurvan-archive"
bash "$REPOSH" "$tmp/root/etc/pacman.conf" >/dev/null
expect 1 "the list gone: back to the mirrorlist, pacman still works" grep -q 'simurvan-archive' "$tmp/root/etc/pacman.conf"
expect 0 "and [multilib] back on the mirrorlist with them" bash -c "sed -n '/^\[multilib\]/,/^\$/p' '$tmp/root/etc/pacman.conf' | grep -qx 'Include = /etc/pacman.d/mirrorlist'"
# ADR 0240: MULTILIB=off (the machine's /etc/simurvan/repo.conf) leaves
# pacman's commented [multilib] as it is; a file with no [multilib] at all
# gets one with it on; aarch64 never (checked with the copy below).
printf '[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n#[multilib]\n#Include = /etc/pacman.d/mirrorlist\n' >"$tmp/ml-off.conf"
printf 'MULTILIB=off\n' >"$tmp/local-off.conf"
SIMURVAN_REPO_LOCAL_CONF="$tmp/local-off.conf" bash "$REPOSH" "$tmp/ml-off.conf" >/dev/null
expect 0 "MULTILIB=off: the commented [multilib] stays commented" grep -qx '#\[multilib\]' "$tmp/ml-off.conf"
expect 1 "and is not switched on" grep -qx '\[multilib\]' "$tmp/ml-off.conf"
printf '[options]\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n' >"$tmp/ml-none.conf"
bash "$REPOSH" "$tmp/ml-none.conf" >/dev/null
expect 0 "no [multilib] at all: one is added, on" test "$(grep -cx '\[multilib\]' "$tmp/ml-none.conf")" = 1
cp "$tmp/ml-none.conf" "$tmp/ml-none.once"
bash "$REPOSH" "$tmp/ml-none.conf" >/dev/null
expect 0 "and a second run adds nothing" cmp -s "$tmp/ml-none.conf" "$tmp/ml-none.once"
expect 1 "needs a file" bash "$REPOSH"
expect 0 "--print" bash "$REPOSH" --print

# x86_64 output is byte for byte what it was before aarch64 (ADR 0018,
# decision 5): tests/fixtures/pacman-repo/*.expected were written by the
# script as of main ae22f94, with @REPO_URL@ for repo.conf's REPO_URL; the
# only changes since are the channel mirror's Server line (ADR 0020),
# @CHANNEL_MIRROR@ for repo.conf's CHANNEL_MIRRORS (one host), and
# [multilib] switched on (ADR 0240).
FX="$ROOT/tests/fixtures/pacman-repo"
REPO_URL_NOW=$(. "$ROOT/packaging/repo.conf"; printf '%s' "$REPO_URL")
CHANNEL_MIRROR_NOW=$(. "$ROOT/packaging/repo.conf"; printf '%s' "$CHANNEL_MIRRORS")
# shellcheck disable=SC2016  # $repo and $arch are pacman's
printf 'Server = https://archive.archlinux.org/repos/2026/11/28/$repo/os/$arch\n' >"$tmp/list"
golden() { # golden <input> <expected> <channel> <archive list or ''>
    cp "$FX/$1" "$tmp/g.conf"
    SIMURVAN_MACHINE=x86_64 SIMURVAN_ARCHIVE_FILE=${4:-$tmp/no-list} bash "$REPOSH" --channel "$3" "$tmp/g.conf" &&
        sed -e "s|@REPO_URL@|$REPO_URL_NOW|g" -e "s|@CHANNEL_MIRROR@|$CHANNEL_MIRROR_NOW|g" "$FX/$2" | cmp -s - "$tmp/g.conf"
}
expect 0 "x86_64: unchanged output, mirrorlist" golden arch-default.conf arch-default.x86_64.expected testing ''
expect 0 "x86_64: unchanged output, dated snapshot" golden arch-default.conf arch-default.x86_64-snapshot.expected testing "$tmp/list"
expect 0 "x86_64: unchanged output, hand-written section, stable" golden x86-handwritten.conf x86-handwritten.x86_64.expected stable ''
# ADR 0240: a commented Server line under pacman's #[multilib] stays
# commented, with and without the dated snapshot: only Include lines are
# pointed at the snapshot, so a live one would be an undated repository
# beside a dated [core] and [extra]. A section with no Include of its own
# gets the managed one.
for ml in multilib-server multilib-server-only; do
    expect 0 "$ml: mirrorlist" golden "$ml.conf" "$ml.x86_64.expected" testing ''
    expect 0 "$ml: dated snapshot" golden "$ml.conf" "$ml.x86_64-snapshot.expected" testing "$tmp/list"
    expect 1 "$ml: no live Server line in [multilib]" bash -c "sed -n '/^\[multilib\]/,\$p' '$tmp/g.conf' | grep -qE '^[[:space:]]*Server[[:space:]]*='"
    expect 0 "$ml: [multilib] has exactly one Include, the snapshot's" test "$(sed -n '/^\[multilib\]/,$p' "$tmp/g.conf" | grep -cx 'Include = /etc/pacman.d/simurvan-archive')" = 1
    cp "$tmp/g.conf" "$tmp/g.once"
    expect 0 "$ml: a second run" env SIMURVAN_ARCHIVE_FILE="$tmp/list" bash "$REPOSH" --channel testing "$tmp/g.conf"
    expect 0 "$ml: changes nothing" cmp -s "$tmp/g.conf" "$tmp/g.once"
done

# aarch64 (ADR 0018, decision 5): the pinned copy and nothing from Arch.
a="$tmp/a64"
mkdir -p "$a/etc/pacman.d"
sed 's/^Architecture = auto$/Architecture = aarch64/' "$FX/arch-default.conf" >"$a/etc/pacman.conf"
cp "$a/etc/pacman.conf" "$tmp/a64.before"
expect 1 "aarch64 without the copy's server lists: refused" bash "$REPOSH" "$a/etc/pacman.conf"
expect 0 "and nothing changed" cmp -s "$a/etc/pacman.conf" "$tmp/a64.before"
for r in core extra; do printf 'Server = %s/aarch64-%s-2026.11.28\n' "$REPO_URL_NOW" "$r" >"$a/etc/pacman.d/simurvan-aarch64-$r"; done
expect 0 "aarch64 with them" bash "$REPOSH" "$a/etc/pacman.conf"
sections() { grep -E '^[[:space:]]*\[[^]]+\][[:space:]]*$' "$1" | tr -d ' ' | tr '\n' ' '; }
expect 0 "only [options] and Simurvan's repositories, in order" test "$(sections "$a/etc/pacman.conf")" = "[options] [simurvan] [simurvan-core] [simurvan-extra] "
expect 0 "[simurvan] reads the channel's aarch64 release" grep -qx "Server = $REPO_URL_NOW/testing-aarch64" "$a/etc/pacman.conf"
expect 0 "the copy comes from the snapshot package's lists" test "$(grep -c '^Include = /etc/pacman.d/simurvan-aarch64-\(core\|extra\)$' "$a/etc/pacman.conf")" = 2
expect 0 "every repository requires signatures" test "$(grep -c '^SigLevel = Required DatabaseRequired$' "$a/etc/pacman.conf")" = 3
expect 0 "Arch's [core] and [extra] are switched off" test "$(grep -c '^#aarch64-off: \[\(core\|extra\)\]$' "$a/etc/pacman.conf")" = 2
expect 1 "aarch64: no [multilib] (ADR 0240: x86_64 only)" grep -qx '\[multilib\]' "$a/etc/pacman.conf"
expect 1 "no live mirror is left" grep -qE '^[[:space:]]*(Include|Server)[[:space:]]*=.*mirrorlist' "$a/etc/pacman.conf"
cp "$a/etc/pacman.conf" "$tmp/a64.once"
expect 0 "a second run" bash "$REPOSH" "$a/etc/pacman.conf"
expect 0 "changes nothing" cmp -s "$a/etc/pacman.conf" "$tmp/a64.once"
expect 0 "a channel change" bash "$REPOSH" --channel stable "$a/etc/pacman.conf"
expect 0 "moves only [simurvan]" bash -c "diff '$tmp/a64.once' '$a/etc/pacman.conf' | grep '^[<>]' | tr '\n' ' ' | grep -qx '< Server = $REPO_URL_NOW/testing-aarch64 < Server = $CHANNEL_MIRROR_NOW/testing-aarch64 > Server = $REPO_URL_NOW/stable-aarch64 > Server = $CHANNEL_MIRROR_NOW/stable-aarch64 '"
expect 0 "a channel already named for aarch64 is not doubled" bash -c "bash '$REPOSH' --channel testing-aarch64 '$a/etc/pacman.conf' >/dev/null && grep -qx 'Server = $REPO_URL_NOW/testing-aarch64' '$a/etc/pacman.conf'"
# "auto" means the machine; a hand-written [simurvan-core] is replaced.
printf '[options]\nArchitecture = auto\n\n[simurvan-core]\nServer = file:///old\n\n[core]\nInclude = /etc/pacman.d/mirrorlist\n\n[mine]\nServer = file:///srv/mine\n' >"$a/etc/pacman.conf"
expect 0 "auto on an aarch64 machine" env SIMURVAN_MACHINE=aarch64 bash "$REPOSH" "$a/etc/pacman.conf"
expect 0 "one [simurvan-core], the marked one" test "$(grep -c '^\[simurvan-core\]$' "$a/etc/pacman.conf")" = 1
expect 1 "with the old server gone" grep -q 'file:///old' "$a/etc/pacman.conf"
expect 0 "other repositories are left alone" bash -c "sed -n '/^\[mine\]/,\$p' '$a/etc/pacman.conf' | grep -qx 'Server = file:///srv/mine'"
expect 0 "--print on aarch64" bash -c "SIMURVAN_MACHINE=aarch64 bash '$REPOSH' --print | grep -qx '\[simurvan-extra\]'"

# setup-user: needs a simurvan binary (SIMURVAN_BIN, or simurvan on PATH).
SETUP="$ROOT/system/usr/share/simurvan/bin/setup-user"

# SH-H1, ADR 0056: no login shell on tty1 starts the desktop. The text
# login comes when the desktop could not start on this screen; the old
# ~/.bash_profile block started it again, so the person never got a shell.
# setup-user --drop-desktop-start (needs no simurvan binary) removes the
# block it wrote, keeps everything else, and leaves a changed one alone.
# shellcheck disable=SC2016  # literal $ in the old block, the stubs and bash -c scripts
{
OLD_START='
# simurvan: start desktop on tty1
if [[ -z ${WAYLAND_DISPLAY:-} && ${XDG_VTNR:-0} -eq 1 ]] && command -v start-hyprland >/dev/null; then
    exec start-hyprland
fi'
dh="$tmp/drop-home"
mkdir -p "$dh/bin"
printf '#!/bin/sh\necho called >>"$HOME/start-hyprland-called"\n' >"$dh/bin/start-hyprland"
chmod +x "$dh/bin/start-hyprland"
drop() { env -i HOME="$dh" PATH=/usr/bin:/bin bash "$SETUP" --drop-desktop-start; }
# What a login shell on tty1 reads (pam_systemd sets XDG_VTNR=1); sourced
# directly, as a host's /etc/profile may set its own PATH.
login_tty1() { rm -f "$dh/start-hyprland-called"; env -i HOME="$dh" PATH="$dh/bin:/usr/bin:/bin" XDG_VTNR=1 bash -c '. "$HOME/.bash_profile"; true'; }
printf '# mine before\nexport EDITOR=nvim\n%s\n# mine after\n' "$OLD_START" >"$dh/.bash_profile"
chmod 640 "$dh/.bash_profile"
login_tty1
expect 0 "SH-H1: the old block starts the desktop at a tty1 login (what is fixed)" test -e "$dh/start-hyprland-called"
expect 0 "SH-H1: --drop-desktop-start runs" drop
login_tty1
expect 1 "SH-H1: after it, a tty1 login gives a shell, no desktop" test -e "$dh/start-hyprland-called"
expect 0 "SH-H1: the person's own lines are kept, in order" test "$(cat "$dh/.bash_profile")" = $'# mine before\nexport EDITOR=nvim\n# mine after'
expect 0 "SH-H1: the file keeps its mode" test "$(stat -c %a "$dh/.bash_profile")" = 640
expect 0 "SH-H1: no temporary left" bash -c '! compgen -G "$1/.bash_profile.??????" >/dev/null' _ "$dh"
expect 0 "SH-H1: a second run changes nothing" bash -c 'b=$(cat "$1/.bash_profile"); "${@:2}" && test "$(cat "$1/.bash_profile")" = "$b"' _ "$dh" env -i HOME="$dh" PATH=/usr/bin:/bin bash "$SETUP" --drop-desktop-start
printf '%s\n' "$OLD_START" | sed 's/exec start-hyprland/exec start-hyprland --mine/' >"$dh/.bash_profile"
cp "$dh/.bash_profile" "$dh/changed"
expect 0 "SH-H1: a block the person changed is left as it is" bash -c '"${@:2}" 2>/dev/null; cmp -s "$1/.bash_profile" "$1/changed"' _ "$dh" env -i HOME="$dh" PATH=/usr/bin:/bin bash "$SETUP" --drop-desktop-start
rm -f "$dh/.bash_profile"
expect 0 "SH-H1: no ~/.bash_profile: nothing made" bash -c '"${@:2}" && test ! -e "$1/.bash_profile"' _ "$dh" env -i HOME="$dh" PATH=/usr/bin:/bin bash "$SETUP" --drop-desktop-start
echo "victim" >"$dh/victim"
printf '%s\n' "$OLD_START" >"$dh/victim"
ln -s "$dh/victim" "$dh/.bash_profile"
drop
expect 0 "SH-H1: a ~/.bash_profile that is a symlink is not rewritten" bash -c 'test -L "$1/.bash_profile" && grep -qx "    exec start-hyprland" "$1/victim"' _ "$dh"
rm -f "$dh/.bash_profile"
expect 0 "SH-H1: the package removes it for each person on upgrade, as that person" \
    bash -c 'grep -q "runuser -u \"\$name\" -- env HOME=\"\$home\" bash /usr/share/simurvan/bin/setup-user --drop-desktop-start" "$1"' _ "$ROOT/packaging/simurvan/simurvan.install"
expect 0 "SH-H1: the greeter's text login runs the text session, never the desktop" \
    bash -c 'grep -qF "exec agreety --cmd \"\$TEXT_SESSION\" >/dev/null" "$1" && ! grep -q "agreety --cmd \"\$SESSION\"" "$1"' _ "$ROOT/system/usr/share/simurvan/bin/greeter"
}
BIN=${SIMURVAN_BIN:-$(command -v simurvan || true)}
if [[ -n $BIN && -x $BIN ]]; then
    h="$tmp/home"
    mkdir -p "$h/bin"
    ln -sf "$BIN" "$h/bin/simurvan"
    su_run() { env -i HOME="$h" PATH="$h/bin:/usr/bin:/bin" XDG_CONFIG_HOME="$h/.config" \
        SIMURVAN_SKEL="$ROOT/system/usr/share/simurvan/skel" SIMURVAN_THEME="${1:-porcelain}" bash "$SETUP"; }
    c="$h/.config"
    # An old install: mako and fuzzel configs written whole by simurvan.
    mkdir -p "$c/mako" "$c/fuzzel"
    # shellcheck disable=SC2016  # literal backticks, as simurvan writes them
    printf '# Generated by `simurvan theme render mako --theme porcelain`. Do not edit;\nwidth=1\n' >"$c/mako/config"
    # shellcheck disable=SC2016
    printf '[main]\nfont=x\n# Generated by `simurvan theme render fuzzel --theme porcelain`. Do not edit;\n' >"$c/fuzzel/fuzzel.ini"
    expect 0 "setup-user runs" su_run porcelain
    expect 0 "old generated mako config kept as .bak" test -f "$c/mako/config.bak"
    expect 0 "mako config includes the theme" grep -qx 'include=~/.config/mako/simurvan-theme' "$c/mako/config"
    expect 0 "fuzzel config includes the theme" grep -qx 'include=~/.config/fuzzel/simurvan-theme.ini' "$c/fuzzel/fuzzel.ini"
    expect 0 "mako theme has do-not-disturb" grep -qx '\[mode=do-not-disturb\]' "$c/mako/simurvan-theme"
    echo "# mine" >>"$c/mako/config"
    expect 0 "setup-user runs again" su_run lapis
    expect 0 "user edits survive a rerun" grep -qx '# mine' "$c/mako/config"
    expect 0 "a theme change reaches mako" grep -q 'theme lapis' "$c/mako/simurvan-theme"
    # CR-14 (ADR 0064): without SIMURVAN_THEME, system.toml's appearance.theme
    # is the theme; a theme that is not built in stops setup-user, and the
    # theme files stay as they were.
    cfg_run() { env -i HOME="$h" PATH="$h/bin:/usr/bin:/bin" XDG_CONFIG_HOME="$h/.config" \
        SIMURVAN_SKEL="$ROOT/system/usr/share/simurvan/skel" bash "$SETUP"; }
    set_theme() { sed -i "s/^theme = .*/theme = \"$1\"/" "$c/simurvan/system.toml"; }
    expect 0 "CR-14: system.toml names a theme" grep -qx 'theme = "sunset"' "$c/simurvan/system.toml"
    expect 0 "CR-14: setup-user renders system.toml's theme" cfg_run
    expect 0 "CR-14: ... which is sunset (ADR 0231)" grep -q 'theme sunset' "$c/mako/simurvan-theme"
    set_theme lapis
    expect 0 "CR-14: setup-user runs after appearance.theme changed" cfg_run
    expect 0 "CR-14: appearance.theme reaches mako" grep -q 'theme lapis' "$c/mako/simurvan-theme"
    set_theme lajvrad
    expect 1 "CR-14: a theme that is not built in stops setup-user" cfg_run
    expect 0 "CR-14: ... and the theme files stay" grep -q 'theme lapis' "$c/mako/simurvan-theme"
    set_theme night
    no_desktop_start() { ! grep -qs 'simurvan: start desktop' "$h/.bash_profile"; }
    expect 0 "SH-H1: setup-user starts no desktop from ~/.bash_profile" no_desktop_start
    # The user layer (ADR 0028): one stub per section, never overwritten.
    for f in monitors env input look apps autostart rules keys; do
        expect 0 "the user layer has $f.lua" test -s "$c/simurvan/$f.lua"
    done
    expect 0 "and the shell's bar.json and panels.json" test -s "$c/simurvan/bar.json" -a -s "$c/simurvan/panels.json"
    echo 'simurvan.apps.browser = "firefox"' >"$c/simurvan/apps.lua"
    expect 0 "setup-user runs a third time" su_run porcelain
    expect 0 "the user's section file survives it" grep -qx 'simurvan.apps.browser = "firefox"' "$c/simurvan/apps.lua"
    # Default apps for files and links, and Chromium on Wayland.
    expect 0 "folders open in Nautilus" grep -qx 'inode/directory=org.gnome.Nautilus.desktop' "$c/mimeapps.list"
    expect 0 "links open in Chromium" grep -qx 'x-scheme-handler/https=chromium.desktop' "$c/mimeapps.list"
    expect 0 "text opens in Neovim" grep -qx 'text/plain=nvim.desktop' "$c/mimeapps.list"
    expect 0 "Chromium runs on Wayland" grep -qx -- '--ozone-platform-hint=auto' "$c/chromium-flags.conf"
else
    echo "skip: setup-user tests (no simurvan binary; set SIMURVAN_BIN)" >&2
fi

# mkinitcpio sources a hook at boot only when it defines run_hook: one
# without it is left out of the image's HOOKS list and never runs (2026-12-01,
# simurvan-shell's override never took effect for that reason).
for h in iso/profile/airootfs/etc/initcpio/hooks/*; do
    expect 0 "initcpio hook $(basename "$h") defines run_hook" grep -qE '^run_hook\(\)' "$h"
    expect 0 "initcpio hook $(basename "$h") has its install file" test -f "iso/profile/airootfs/etc/initcpio/install/$(basename "$h")"
done

# The live initramfs (ADR 0035): Simurvan's own hook list, the one
# iso/build.sh checks, with no network boot and no filesystems hook; the
# live root image's file system comes from simurvan-medium instead.
lconf=iso/profile/airootfs/etc/mkinitcpio.conf.d/archiso.conf
lhooks=$(grep '^HOOKS=' "$lconf" 2>/dev/null)
expect 0 "the live initramfs's hooks are the ones iso/build.sh checks" \
    grep -qxF "live_hooks='$lhooks'" iso/build.sh
for h in archiso_pxe_common archiso_pxe_nbd archiso_pxe_http archiso_pxe_nfs filesystems kms autodetect block; do
    expect 1 "the live initramfs has no $h hook" grep -qE "^HOOKS=\(.*[( ]${h}[ )]" "$lconf"
done
for h in plymouth simurvan-shell archiso simurvan-medium simurvan-storage keyboard microcode; do
    expect 0 "the live initramfs has the $h hook" grep -qE "^HOOKS=\(.*[( ]${h}[ )]" "$lconf"
done
expect 0 "the live initramfs is zstd" grep -qx 'COMPRESSION="zstd"' "$lconf"
# ADR 0070, amendment of 2026-12-09: bochs (QEMU's standard VGA) is loaded
# before Plymouth's hook, so the boot screen opens its card from the first
# frame. From the live root it replaced simpledrm under the Simurgh: the
# bird froze, and its first mode set cleared the screen (run 48280607667,
# a torn black frame at 23 s at 2560x1600).
expect 0 "the live initramfs loads bochs, and only bochs, before its hooks" grep -qx 'MODULES=(bochs)' "$lconf"
expect 0 "and iso/build.sh checks it" grep -qF "[[ \$(grep '^MODULES=' \"\$hooks_conf\") == 'MODULES=(bochs)' ]]" iso/build.sh
expect 0 "and finds bochs in the built image" grep -qE '^    ahci .* simpledrm bochs; do$' iso/build.sh
expect 1 "no GPU driver that needs firmware is loaded before the root" grep -qE '^MODULES=\(.*(amdgpu|radeon|i915|xe|nouveau|nvidia)' "$lconf"
expect 0 "simurvan-medium adds the live root image's squashfs" \
    grep -qx '    add_module "squashfs"' iso/profile/airootfs/etc/initcpio/install/simurvan-medium
expect 0 "iso/build.sh holds the live initramfs to a size budget" \
    grep -qE '^LIVE_INITRAMFS_BUDGET=\$\(\([0-9]+ << 20\)\)$' iso/build.sh

# Compression profiles (ADR 0037, iso/compression.sh): release is the
# default and what profiledef.sh carries; fast is zstd; nothing else is a
# profile; a fast build is never signed and never built on a tag.
comp() { bash -c 'source iso/compression.sh && iso_compression "$1" && printf "%s %s %s" "$SFS_COMP" "$IMAGE_ZSTD_LEVEL" "${SFS_OPTS[*]}"' _ "$1"; }
expect 0 "release: xz live root with the x86 filter, zstd -19 image" \
    test "$(comp release)" = "xz 19 -comp xz -Xbcj x86 -b 1M -Xdict-size 1M"
expect 0 "fast: zstd live root and image" test "$(comp fast)" = "zstd 6 -comp zstd -Xcompression-level 6 -b 1M"
expect 1 "no other compression profile" comp quick
expect 1 "an empty profile is refused" comp ''
# prof PROFILE FILE: FILE (a copy of profiledef.sh) given PROFILE's options.
prof() { (source iso/compression.sh && iso_compression "$1" && iso_profile_sfs "$2"); }
fast_line="airootfs_image_tool_options=('-comp' 'zstd' '-Xcompression-level' '6' '-b' '1M')"
cp iso/profile/profiledef.sh "$tmp/profiledef.sh"
expect 0 "profiledef.sh carries the release squashfs options" prof release "$tmp/profiledef.sh"
expect 0 "and a release build leaves it as it is" cmp -s "$tmp/profiledef.sh" iso/profile/profiledef.sh
expect 0 "a fast build's squashfs options" prof fast "$tmp/profiledef.sh"
expect 0 "replace that line" grep -qxF "$fast_line" "$tmp/profiledef.sh"
expect 0 "and only that line" test "$(diff "$tmp/profiledef.sh" iso/profile/profiledef.sh | grep -c '^[<>]')" = 2
printf 'x\nairootfs_image_tool_options=(a)\nairootfs_image_tool_options=(b)\n' >"$tmp/twice.sh"
expect 1 "a profile with two squashfs option lines is refused" prof fast "$tmp/twice.sh"
expect 2 "build.sh refuses an unknown compression profile" env SIMURVAN_ISO_COMPRESSION=quick bash iso/build.sh
# SH-24: --bin or --out without its value is a usage error (exit 2, the
# usage line), not bash's "unbound variable".
for opt in --bin --out; do
    expect 2 "build.sh $opt without a value is a usage error" bash iso/build.sh "$opt"
    expect 0 "... that names $opt and shows the usage" bash -c "bash iso/build.sh $opt 2>&1 | grep -q -- '$opt needs a value' && bash iso/build.sh $opt 2>&1 | grep -qF 'usage: iso/build.sh [--bin PATH] [--out DIR]'"
    expect 1 "... never bash's unbound variable" bash -c "bash iso/build.sh $opt 2>&1 | grep -q 'unbound variable'"
done
expect 1 "build.sh never signs a fast build" env SIMURVAN_ISO_COMPRESSION=fast SIMURVAN_MEDIUM_KEY=/k bash iso/build.sh
expect 0 "and says why" bash -c 'SIMURVAN_ISO_COMPRESSION=fast SIMURVAN_MEDIUM_KEY=/k bash iso/build.sh 2>&1 | grep -q "never signed"'
expect 1 "build.sh builds no fast ISO on a tag" env SIMURVAN_ISO_COMPRESSION=fast GITHUB_REF=refs/tags/v1.0.0 bash iso/build.sh
# Every time the ISO carries is its commit's (audit SH-16): build.sh
# exports SOURCE_DATE_EPOCH from the commit before anything else runs and
# says so; the unknown compression stops it right after, before root.
epoch=$(git -c safe.directory="$ROOT" -C "$ROOT" log -1 --format=%ct)
expect 0 "SH-16: build.sh dates the build by its commit's time, not the clock" \
    bash -c "env -u SOURCE_DATE_EPOCH SIMURVAN_ISO_COMPRESSION=quick bash iso/build.sh 2>&1 | grep -qx '==> timestamps: SOURCE_DATE_EPOCH=$epoch, the time of commit [0-9a-f]\{12\}'"
expect 0 "SH-16: a SOURCE_DATE_EPOCH the caller set is kept" \
    bash -c "SOURCE_DATE_EPOCH=1700000000 SIMURVAN_ISO_COMPRESSION=quick bash iso/build.sh 2>&1 | grep -qx '==> timestamps: SOURCE_DATE_EPOCH=1700000000, as set by the caller'"
expect 1 "SH-16: a SOURCE_DATE_EPOCH that is not seconds stops the build" env SOURCE_DATE_EPOCH=yesterday SIMURVAN_ISO_COMPRESSION=quick bash iso/build.sh
nogit=$tmp/nogit
mkdir -p "$nogit/iso"
cp iso/build.sh iso/compression.sh "$nogit/iso/"
expect 1 "SH-16: outside a git checkout, without SOURCE_DATE_EPOCH, it stops instead of using the clock" \
    env -u SOURCE_DATE_EPOCH GIT_CEILING_DIRECTORIES="$tmp" SIMURVAN_ISO_COMPRESSION=quick bash "$nogit/iso/build.sh"
expect 0 "SH-16: ... and says how to go on" \
    bash -c "env -u SOURCE_DATE_EPOCH GIT_CEILING_DIRECTORIES='$tmp' SIMURVAN_ISO_COMPRESSION=quick bash '$nogit/iso/build.sh' 2>&1 | grep -q 'build from a git checkout, or set SOURCE_DATE_EPOCH'"

expect 0 "the release workflow builds release explicitly" grep -qE '^ +SIMURVAN_ISO_COMPRESSION: release$' .github/workflows/iso.yml
expect 1 "the release workflow never builds fast" grep -qE 'SIMURVAN_ISO_COMPRESSION[:=].*fast' .github/workflows/iso.yml
expect 0 "the ISO E2E builds fast only for a pull request" \
    grep -qF "SIMURVAN_ISO_COMPRESSION: \${{ github.event_name == 'pull_request' && 'fast' || 'release' }}" .github/workflows/iso-e2e.yml
expect 0 "and nothing else in it sets the compression (a run by hand builds release)" \
    test "$(grep -cE 'SIMURVAN_ISO_COMPRESSION[:=]' .github/workflows/iso-e2e.yml)" = 1
expect 0 "the image build names the tar's largest files and directories (a size jump is read, not guessed)" \
    bash -c 'grep -q "the largest files the tar carries" iso/make-image.sh && grep -q "the tar by directory" iso/make-image.sh'

# iso/image-lib.sh: what the image build removes before it packs, against
# a stand-in root. The boot-backup hook's copy of the host's kernel files
# (95-simurvan-boot-backup.hook, fired by Simurvan's Plymouth in the own
# packages' transaction, ADR 0049) made the tar 57 MiB bigger; the install
# makes its own copy in step 10.
# shellcheck disable=SC2016  # bash -c and grep -F read their text as written
{
img=$tmp/image-root
for f in boot/vmlinuz-linux boot/initramfs-linux.img boot/intel-ucode.img \
    var/lib/simurvan/boot/vmlinuz-linux var/lib/simurvan/boot/initramfs-linux.img \
    var/lib/simurvan/.boot.new/vmlinuz-linux var/lib/simurvan/.boot.old/vmlinuz-linux \
    var/lib/simurvan/other/kept etc/pacman.d/gnupg/pubring.gpg etc/pacman.d/mirrorlist etc/machine-id \
    var/cache/pacman/pkg/a.pkg.tar.zst var/log/pacman.log tmp/x var/tmp/y usr/bin/pacman; do
    install -D /dev/null "$img/$f"
done
expect 0 "image_prune runs on a built root" bash -c 'source iso/image-lib.sh && image_prune "$1"' _ "$img"
expect 1 "it leaves no copy of this build's kernel files (/var/lib/simurvan/boot)" \
    bash -c 'ls -A "$1/var/lib/simurvan" | grep -qE "^(boot|\.boot\.new|\.boot\.old)$"' _ "$img"
expect 0 "nor the initramfs built here, the keyring, the machine id, the cache, the logs, the scratch files" \
    bash -c 'r=$1; for f in boot/initramfs-linux.img etc/pacman.d/gnupg etc/machine-id var/cache/pacman/pkg/a.pkg.tar.zst var/log/pacman.log tmp/x var/tmp/y; do [[ ! -e $r/$f ]] || exit 1; done' _ "$img"
expect 0 "and keeps the system's own files and the kernel (boot.tar.zst)" \
    bash -c 'r=$1; for f in boot/vmlinuz-linux boot/intel-ucode.img var/lib/simurvan/other/kept etc/pacman.d/mirrorlist usr/bin/pacman var/cache/pacman/pkg var/log; do [[ -e $r/$f ]] || exit 1; done' _ "$img"
expect 1 "image_prune refuses a missing root" bash -c 'source iso/image-lib.sh && image_prune "$1/nowhere"' _ "$tmp"
expect 0 "make-image prunes through it and refuses a tar that still carries the copy" \
    bash -c 'grep -q "^image_prune \"\$tgt\"" iso/make-image.sh && grep -qF "root.tar.zst carries this build'"'"'s copy of the kernel files" iso/make-image.sh'
# image_owner: pacman --root wants the file under the root (/usr/... is
# outside it and owned by no one: every owner of #131's list was empty).
fakebin=$tmp/fakebin
install -d "$fakebin"
cat >"$fakebin/pacman" <<'EOF'
#!/usr/bin/env bash
# A stand-in: owns ROOT/usr/lib/libLLVM.so.23.1 as llvm-libs, nothing else.
[[ $1 == --root && $3 == -Qoq && $4 == -- ]] || exit 2
[[ $5 == "$2/usr/lib/libLLVM.so.23.1" ]] && { echo llvm-libs; exit 0; }
echo "error: No package owns $5" >&2
exit 1
EOF
chmod +x "$fakebin/pacman"
own() { PATH=$fakebin:$PATH bash -c 'source iso/image-lib.sh && image_owner "$1" "$2"' _ "$@"; }
expect 0 "image_owner names the package of a file the tar carries" test "$(own "$img" usr/lib/libLLVM.so.23.1)" = llvm-libs
expect 0 "with the ./ tar writes" test "$(own "$img" ./usr/lib/libLLVM.so.23.1)" = llvm-libs
expect 0 "and says so when no package owns it" test "$(own "$img" var/lib/simurvan/boot/initramfs-linux.img)" = "no package"
expect 0 "make-image names each large file's package through it" grep -qF '"$(image_owner "$tgt" "$path")"' iso/make-image.sh
}

# SH-L4: make-image takes each of the ISO's own packages from PKGS. With
# two builds of one there, `sort | tail -n1` took simurvan-0.9.0 over
# simurvan-0.10.0 (lexical order) and the check after it checked the same
# file. The image never guesses: exactly one build of each, or it stops.
own_pkgs=$tmp/own-pkgs
mkdir -p "$own_pkgs"
: >"$own_pkgs/simurvan-0.9.0-1-x86_64.pkg.tar.zst"
: >"$own_pkgs/simurvan-0.10.0-1-x86_64.pkg.tar.zst"
: >"$own_pkgs/simurvan-keyring-20261201-1-any.pkg.tar.zst"
: >"$own_pkgs/simurvan-keyring-20261201-1-any.pkg.tar.zst.sig"
: >"$own_pkgs/simurvan-nvim-2026.12.18-1-x86_64.pkg.tar.zst"
: >"$own_pkgs/yaru-icon-theme-27.04.0-1-x86_64.pkg.tar.zst"
pick() { bash -c 'source iso/image-lib.sh && image_own_package "$1" "$2"' _ "$own_pkgs" "$1"; }
expect 1 "SH-L4: two builds of simurvan: refused, never one picked by name" pick simurvan
# shellcheck disable=SC2016  # bash -c reads $1 itself
expect 0 "SH-L4: ... and it says which" bash -c 'source iso/image-lib.sh; image_own_package "$1" simurvan 2>&1 | grep -q "simurvan-0.9.0-1-x86_64.pkg.tar.zst"' _ "$own_pkgs"
rm -f "$own_pkgs/simurvan-0.9.0-1-x86_64.pkg.tar.zst"
expect 0 "SH-L4: one build: that one" test "$(pick simurvan 2>/dev/null)" = "$own_pkgs/simurvan-0.10.0-1-x86_64.pkg.tar.zst"
expect 0 "SH-L4: simurvan-keyring is not simurvan, and its signature is not a package" test "$(pick simurvan-keyring 2>/dev/null)" = "$own_pkgs/simurvan-keyring-20261201-1-any.pkg.tar.zst"
expect 0 "ADR 0235: simurvan-nvim is not simurvan, and is taken by its own name" test "$(pick simurvan-nvim 2>/dev/null)" = "$own_pkgs/simurvan-nvim-2026.12.18-1-x86_64.pkg.tar.zst"
expect 1 "SH-L4: none: refused" pick greetd
expect 0 "ADR 0235: the image installs and checks simurvan-nvim (both lists)" test "$(grep -c 'greetd simurvan-nvim' iso/make-image.sh)" -eq 2
expect 0 "ADR 0235: the ISO build takes or builds simurvan-nvim" grep -q '^own_pkg simurvan-nvim ' iso/build.sh
expect 0 "ADR 0235: ... and stops when it has none" grep -qF 'pkgs/simurvan-nvim-[0-9]*.pkg.tar.*' iso/build.sh
expect 0 "ADR 0236: yaru-icon-theme is taken by its own name" test "$(pick yaru-icon-theme 2>/dev/null)" = "$own_pkgs/yaru-icon-theme-27.04.0-1-x86_64.pkg.tar.zst"
expect 0 "ADR 0236: the image installs and checks yaru-icon-theme (both lists)" test "$(grep -c 'simurvan-nvim yaru-icon-theme' iso/make-image.sh)" -eq 2
# shellcheck disable=SC2016  # grep -F reads its text as written
expect 0 "ADR 0236: the ISO build takes or builds yaru-icon-theme" grep -qxF 'own_pkg yaru-icon-theme "${SIMURVAN_YARU_CACHE:-}"' iso/build.sh
expect 0 "ADR 0236: ... and stops when it has none" grep -qF 'pkgs/yaru-icon-theme-[0-9]*.pkg.tar.*' iso/build.sh
expect 0 "ADR 0236: ISO E2E keeps the yaru-icon-theme built there" grep -q 'SIMURVAN_YARU_CACHE: /var/cache/simurvan-yaru' .github/workflows/iso-e2e.yml
expect 0 "ADR 0236: the Packages workflow builds it when not published" grep -q 'for p in quickshell hyprland plymouth greetd simurvan-nvim yaru-icon-theme yay heroic-games-launcher; do' .github/workflows/packages.yml
expect 0 "ADR 0236: ... and a publish keeps the published file" grep -q '^NEVER_SAME_BYTES=".* yaru-icon-theme yay heroic-games-launcher"$' packaging/publish-github.sh
# shellcheck disable=SC2016  # grep -F reads its text as written
expect 0 "SH-L4: make-image takes its packages through it" grep -qF 'f=$(image_own_package "$own" "$p")' iso/make-image.sh

# SH-M4: the medium's signing key (for a release, the repository key)
# never outlives a build that fails after importing it. iso/build.sh needs
# root, archiso and minutes, so its own lines from the key's directory to
# the fingerprint check run here, with gpg, then a later step failing under
# set -e (mkarchiso, make-image, any die): the key's directory must be gone
# and its gpg-agent stopped. The ISO build in CI proves the whole path.
mkey=$tmp/medium-key
mkdir -p "$mkey"
# shellcheck disable=SC2016  # $WORK and $MFPR are build.sh's text, matched as written
sed -n '/^MGPG=\$WORK\/medium-gnupg$/,/^\[\[ \$MFPR =~/p' iso/build.sh >"$mkey/block.sh"
expect 0 "SH-M4: build.sh's medium key block is found" grep -q 'quick-generate-key' "$mkey/block.sh"
if command -v gpg >/dev/null && command -v gpgconf >/dev/null; then
    # shellcheck disable=SC2016  # $WORK and $MGPG expand in run.sh, not here
    {
        printf 'set -Eeuo pipefail\nshopt -s inherit_errexit\nWORK=%q\n' "$mkey/work"
        printf 'say() { :; }\ndie() { exit 1; }\nmkdir -p "$WORK"\n'
        cat "$mkey/block.sh"
        # Where the build would sign, a step that fails later instead.
        printf 'echo "$MGPG" >%q\nfalse\n' "$mkey/home"
    } >"$mkey/run.sh"
    expect 1 "SH-M4: the build fails after the import" env -u SIMURVAN_MEDIUM_KEY GNUPGHOME="$mkey/none" bash "$mkey/run.sh"
    expect 0 "SH-M4: ... the key was in the work directory" test "$(cat "$mkey/home" 2>/dev/null)" = "$mkey/work/medium-gnupg"
    expect 1 "SH-M4: ... and is not left there" test -e "$mkey/work/medium-gnupg"
    expect 1 "SH-M4: ... nor its gpg-agent running" pgrep -f -- "--homedir $mkey/work/medium-gnupg"
    gpgconf --homedir "$mkey/work/medium-gnupg" --kill all >/dev/null 2>&1
else
    echo "SKIP SH-M4: no gpg here (the shell job has it)"
fi
expect 0 "SH-M4: the success path forgets the key the same way" grep -qx 'forget_medium_key' iso/build.sh

printf '%d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
