#!/usr/bin/env bash
# Build the simurvan package with makepkg, install it, and check it. Runs as
# root on Arch Linux (CI: the archlinux container). Changes the machine:
# never run it on yours.
set -uo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() { # check <name> <cmd...>
    local name=$1
    shift
    local log
    log=$(mktemp)
    if "$@" >"$log" 2>&1; then PASS=$((PASS + 1)); else
        FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$name"
        tail -n 15 "$log" | sed 's/^/    | /'
    fi
    rm -f "$log"
}

# The build's work copy is on disk, never in /tmp: arch-chroot mounts a
# tmpfs there that simurvan's builds outgrew (build-packages.sh).
check "the work copy is not under /tmp" bash -c "grep -qx 'work=\$(mktemp -d -p /var/tmp simurvan-build.XXXXXX)' '$ROOT/packaging/build-packages.sh' && ! grep -qE '^work=\\\$\(mktemp -d\)' '$ROOT/packaging/build-packages.sh'"

((EUID == 0)) || { echo "run as root" >&2; exit 2; }
out=$(mktemp -d)
# The archlinux container image skips docs (NoExtract = usr/share/doc/*
# ...); a real system installs them, so the test does too.
sed -i -E 's/^[[:space:]]*NoExtract/#&/' /etc/pacman.conf
pacman -S --needed --noconfirm snapper btrfs-progs pacman-contrib fakeroot >/dev/null
"$ROOT/packaging/build-packages.sh" "$out" || { echo "FAIL build"; exit 1; }
pkg=$(compgen -G "$out/simurvan-[0-9]*.pkg.tar.*" | head -n1)
snap=$(compgen -G "$out/simurvan-snapshot-*.pkg.tar.*" | head -n1)
check "a package was built" test -n "$pkg"
# installer/install.sh builds only the keyring (no Rust) to trust the repository.
konly=$(mktemp -d)
check "--only simurvan-keyring builds it" bash "$ROOT/packaging/build-packages.sh" "$konly" --only simurvan-keyring
check "and nothing else" bash -c "ls '$konly' | grep -v '\.sig\$' | grep -qvx 'simurvan-keyring-.*' && exit 1; compgen -G '$konly/simurvan-keyring-*.pkg.tar.*' >/dev/null"
# The snapshot package: the testing date from snapshot.conf, as its version
# and in its server list.
# shellcheck source=../packaging/snapshot.conf
source "$ROOT/packaging/snapshot.conf"
check "the snapshot package was built" test -n "$snap"
check "its version is the snapshot date" bash -c "[[ \$(basename '$snap') == simurvan-snapshot-${SNAPSHOT//\//.}-[0-9]*-any.pkg.tar.* ]]"
check "it installs (simurvan depends on it)" pacman -U --noconfirm "$snap"
check "its list names the archive for that day" grep -qxF "Server = $ARCHIVE_URL/$SNAPSHOT/\$repo/os/\$arch" /etc/pacman.d/simurvan-archive
check "the live mirrors serve package files only" bash -c "[[ \$(grep -c '^CacheServer = https://.*/\\\$repo/os/\\\$arch\$' /etc/pacman.d/simurvan-archive) == $(wc -w <<<"$PACKAGE_CACHES") ]] && ! grep -E '^Server' /etc/pacman.d/simurvan-archive | grep -v '/$SNAPSHOT/'"
check "and nothing else" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-archive) == $((1 + $(wc -w <<<"$ARCHIVE_MIRRORS"))) ]]"
# aarch64 (ADR 0018): the copy's releases for the same date, the tags
# aarch64-snapshot.sh publishes, on the repository host and its mirrors.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
for r in core extra; do
    check "its aarch64 $r list names the copy's release for that day" grep -qxF "Server = $REPO_URL/$(bash "$ROOT/packaging/aarch64-snapshot.sh" tag "$r")" "/etc/pacman.d/simurvan-aarch64-$r"
    check "and one server per host" bash -c "[[ \$(grep -c '^Server' /etc/pacman.d/simurvan-aarch64-$r) == $((1 + $(wc -w <<<"$REPO_MIRRORS"))) ]]"
done
check "the lock is for that day" grep -qxF "date=$SNAPSHOT" "$ROOT/packaging/aarch64.lock"
# ADR 0028: a system installed before Simurvan's one home (the package on
# main while that is the old layout: programs in /usr/lib/simurvan) is
# upgraded in place by the new package, and every old path still works.
old=$(mktemp -d)
git config --global --add safe.directory '*' 2>/dev/null || true
if git -C "$ROOT" fetch -q --depth=1 origin main 2>/dev/null &&
    git -C "$ROOT" worktree add -q --detach "$old/os" FETCH_HEAD 2>/dev/null; then
    bsdtar -xOf "$pkg" usr/bin/simurvan >"$old/simurvan" && chmod 755 "$old/simurvan"
    if bash "$old/os/packaging/build-packages.sh" "$old/out" --bin "$old/simurvan" --only simurvan >"$old/build.log" 2>&1; then
        oldpkg=$(compgen -G "$old/out/simurvan-[0-9]*.pkg.tar.*" | head -n1)
        check "main's package installs first" pacman -U --noconfirm "$oldpkg"
        if [[ -f /usr/lib/simurvan/greeter && ! -L /usr/lib/simurvan/greeter ]]; then
            echo "    (main still has the old layout: testing the upgrade from it)"
            upgraded_from_old=1
        fi
    else
        check "main's package builds" false
        tail -n 20 "$old/build.log"
    fi
    git -C "$ROOT" worktree remove --force "$old/os" 2>/dev/null || true
else
    echo "    (no origin/main to upgrade from: skipped)"
fi
check "it installs" pacman -U --noconfirm "$pkg"
if [[ ${upgraded_from_old:-} == 1 ]]; then
    check "after the upgrade the old greeter path is a link into bin/" bash -c '[[ -L /usr/lib/simurvan/greeter && -x /usr/lib/simurvan/greeter ]]'
    check "and greetd's configuration moved with it" grep -qx 'ExecStart=/usr/bin/greetd --config /usr/share/simurvan/config/greetd.toml' /usr/lib/systemd/system/greetd.service.d/simurvan.conf
    check "nothing of the old layout is left behind" bash -c '! test -e /usr/share/simurvan/greetd.toml && ! test -e /usr/share/simurvan/hypr/greeter.lua'
fi
check "pacman owns /usr/bin/simurvan" bash -c 'pacman -Qqo /usr/bin/simurvan | grep -qx simurvan'
qkk=$(pacman -Qkk simurvan 2>&1)
check "every file is as packaged" pacman -Qkk simurvan || true
grep -q 'simurvan: [0-9]* total files, 0 altered files' <<<"$qkk" || printf '%s\n' "$qkk"
for f in /usr/lib/systemd/system/simurvan-update-recover.service \
    /usr/lib/systemd/system/simurvan-boot-check.service \
    /usr/share/libalpm/hooks/96-simurvan-limine.hook \
    /usr/lib/systemd/system/simurvan-firstboot.service \
    /usr/lib/systemd/system/simurvan-apps-online.service \
    /usr/lib/systemd/system/simurvan-hardware-later.service \
    /usr/lib/systemd/system/simurvan-hardware-later.timer \
    /usr/lib/systemd/system/simurvan-hardware-check.service \
    /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook \
    /usr/share/libalpm/hooks/00-simurvan-modules-save.hook \
    /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook \
    /etc/snapper/filters/simurvan.txt \
    /usr/share/simurvan/bin/greeter /usr/share/simurvan/bin/session /usr/share/simurvan/bin/pacman-fetch \
    /usr/share/simurvan/config/greetd.toml /usr/share/simurvan/config/repo.conf /usr/share/simurvan/config/hardware.toml \
    /usr/share/simurvan/greeter/hyprland.lua /usr/share/simurvan/hypr/layers.lua \
    /usr/share/simurvan/shell/greeter.qml /usr/share/simurvan/shell/components/Light.qml \
    /usr/share/simurvan/shell/bar/Island.qml /usr/share/simurvan/shell/panels/Panel.qml \
    /usr/share/simurvan/shell/settings/bar.json /usr/share/simurvan/shell/services/Layers.qml \
    /usr/lib/systemd/system/greetd.service.d/simurvan.conf \
    /usr/lib/systemd/system/plymouth-quit.service.d/simurvan-night.conf /usr/share/simurvan/bin/console-night \
    /usr/lib/systemd/system/plymouth-quit.service.d/simurvan-retain.conf \
    /usr/lib/systemd/system/simurvan-machine.service \
    /usr/lib/systemd/system/simurvan-text-login.service /usr/lib/systemd/system/simurvan-login-watch.service \
    /usr/lib/systemd/system/simurvan-display-fallback.service \
    /usr/share/simurvan/bin/login-fallback \
    /usr/share/simurvan/bin/setup-user /usr/share/simurvan/bin/firstboot \
    /usr/share/simurvan/hypr/simurvan.lua /usr/share/simurvan/shell/shell.qml \
    /usr/share/simurvan/themes/chini.json /usr/share/simurvan/themes/lajvard.json \
    /usr/share/simurvan/skel/hypr/hyprland.lua /usr/share/simurvan/skel/simurvan/keys.lua \
    /usr/share/simurvan/boot/limine.png /usr/share/simurvan/boot/plymouth/simurvan.script \
    /usr/share/plymouth/themes/simurvan/simurvan.script \
    /usr/share/simurvan/fonts/simurvan-16.psf.gz /usr/share/kbd/consolefonts/simurvan-16.psf.gz; do
    check "ships $f" test -f "$f"
done
for s in monitors env input look apps autostart rules keys; do
    check "the $s section is sealed" grep -q "  ./hypr/$s.lua\$" /usr/share/simurvan/MANIFEST.sha256
done
programs_sealed() {
    local p
    for p in greeter session text-session setup-user firstboot console-font pacman-fetch pacman-repo apps-online open-app hardware-later hardware-notice; do
        test -x "/usr/share/simurvan/bin/$p" && grep -q "  ./bin/$p\$" /usr/share/simurvan/MANIFEST.sha256 || return 1
    done
}
only_old_links() {
    local f
    for f in /usr/lib/simurvan/*; do
        test -L "$f" -a -e "$f" || return 1
    done
    [[ $(readlink /usr/lib/simurvan/greeter) == ../../share/simurvan/bin/greeter ]]
}
fonts_copied() {
    local f c
    for f in /usr/share/simurvan/fonts/*.psf.gz; do
        c=/usr/share/kbd/consolefonts/${f##*/}
        test ! -L "$c" && cmp -s "$f" "$c" || return 1
    done
}
check "Simurvan's programs are executable and sealed" programs_sealed
check "only the old links are left in /usr/lib/simurvan" only_old_links
check "the old pacman.conf writer still runs through its link" bash -c 'bash /usr/lib/simurvan/pacman-repo.sh --print | grep -q "^# BEGIN simurvan repository"'
check "the Plymouth theme is a real copy of its source" bash -c 'test ! -L /usr/share/plymouth/themes/simurvan/simurvan.script && cmp -s /usr/share/plymouth/themes/simurvan/simurvan.script /usr/share/simurvan/boot/plymouth/simurvan.script'
check "the console fonts are real copies of their source" fonts_copied
check "greetd runs Simurvan's greeter from its one home" bash -c 'grep -qx "ExecStart=/usr/bin/greetd --config /usr/share/simurvan/config/greetd.toml" /usr/lib/systemd/system/greetd.service.d/simurvan.conf && grep -qx "command = \"/usr/share/simurvan/bin/greeter\"" /usr/share/simurvan/config/greetd.toml'
check "the machine layer service is enabled (ADR 0028)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-machine.service
check "the recovery service is enabled" test -L /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
check "the boot check is enabled (ADR 0021)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-boot-check.service
check "the hardware check at every boot is enabled (ADR 0046)" test -L /etc/systemd/system/multi-user.target.wants/simurvan-hardware-check.service
check "the hook runs the packaged binary" grep -qx 'Exec = /usr/bin/simurvan boot backup' /usr/share/libalpm/hooks/95-simurvan-boot-backup.hook
check "the modules hooks run the packaged binary" bash -c 'grep -qx "Exec = /usr/bin/simurvan boot modules-save" /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx AbortOnFail /usr/share/libalpm/hooks/00-simurvan-modules-save.hook && grep -qx "Exec = /usr/bin/simurvan boot modules-restore" /usr/share/libalpm/hooks/94-simurvan-modules-restore.hook'
check "the sealed files match their manifest" bash -c 'cd /usr/share/simurvan && sha256sum -c --quiet MANIFEST.sha256'
check "the manifest does not list itself" bash -c '! grep -q MANIFEST /usr/share/simurvan/MANIFEST.sha256'
check "nothing under /usr/local" bash -c '! pacman -Qlq simurvan | grep -q "^/usr/local"'
check "the binary runs" simurvan --version
# The keyring package: pacman trusts the repository key after installing it.
# shellcheck source=../packaging/repo.conf
source "$ROOT/packaging/repo.conf"
kr=$(compgen -G "$out/simurvan-keyring-*.pkg.tar.*" | head -n1)
check "the keyring package was built" test -n "$kr"
check "it installs" pacman -U --noconfirm "$kr"
check "pacman trusts the repository key" bash -c "gpg --homedir /etc/pacman.d/gnupg --with-colons --list-keys $REPO_KEY_FPR | awk -F: '\$1 == \"pub\" { exit !(\$2 == \"f\" || \$2 == \"u\") }'"
check "the key on disk is the one repo.conf names" bash -c "gpg --show-keys --with-colons /usr/share/pacman/keyrings/simurvan.gpg | grep -qx 'fpr:::::::::$REPO_KEY_FPR:'"
check "the keyring records when the key expires" bash -c "[[ \$(cat /usr/share/pacman/keyrings/simurvan.expires) =~ ^[0-9]+$ ]]"
# An upgrade rewrites an existing [simurvan] section to the package's
# repo.conf (here: a hand-written one).
cp /etc/pacman.conf "$out/pacman.conf.orig"
sed -i 's|^\[core\]$|[simurvan]\nSigLevel = Required DatabaseRequired\nServer = https://example.invalid/testing\n\n[core]|' /etc/pacman.conf
check "reinstall (post_upgrade)" pacman -U --noconfirm "$pkg"
check "the section is now the managed one" grep -q '^# BEGIN simurvan repository' /etc/pacman.conf
check "pointing at repo.conf's server" bash -c "! grep -q example.invalid /etc/pacman.conf"
check "and Arch's repositories at the snapshot" bash -c "[[ \$(sed -n '/^\[core\]/,/^\[/p' /etc/pacman.conf | grep -c '^Include = /etc/pacman.d/simurvan-archive') == 1 ]]"
# Arch alone, from the snapshot, with a database of its own: syncing
# [simurvan] here would need the published key in this container's pacman
# keyring, which is not what this checks (iso-e2e syncs it on a real install).
mkdir -p "$out/db"
printf '[options]\nArchitecture = auto\nSigLevel = Required DatabaseOptional\n\n[core]\nInclude = /etc/pacman.d/simurvan-archive\n\n[extra]\nInclude = /etc/pacman.d/simurvan-archive\n' >"$out/arch.conf"
check "pacman syncs Arch from the snapshot" pacman --config "$out/arch.conf" --dbpath "$out/db" -Sy
check "and finds hyprland in it" pacman --config "$out/arch.conf" --dbpath "$out/db" -Si hyprland
mkdir -p /etc/simurvan && echo 'REPO_CHANNEL=stable' >/etc/simurvan/repo.conf
check "reinstall with a chosen channel" pacman -U --noconfirm "$pkg"
check "the chosen channel is kept" grep -q '^Server = .*/stable$' /etc/pacman.conf
rm -f /etc/simurvan/repo.conf
cp "$out/pacman.conf.orig" /etc/pacman.conf
check "it removes cleanly" pacman -R --noconfirm simurvan simurvan-snapshot
check "the service link went with it" test ! -e /etc/systemd/system/multi-user.target.wants/simurvan-update-recover.service
rm -rf -- "$out"
echo "$PASS passed, $FAIL failed"
((FAIL == 0))
