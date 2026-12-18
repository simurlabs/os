#!/usr/bin/env bash
# Inside the disposable VM, as root: install the desktop (Hyprland 0.57,
# Quickshell 0.3.2 and the simurvan shell, set up exactly as simurvan-install
# and setup-user do), log the user in on tty1 so .bash_profile starts
# Hyprland (this VM's own line: it has no greetd, and setup-user starts no
# desktop, ADR 0056), wait for shots.sh to take screenshots with grim, then copy them
# and the logs to the FAT /boot disk, which the host can read.
set -uo pipefail
OUT=/boot/shots
mkdir -p "$OUT"
log() { printf 'SHOT: %s\n' "$*"; printf '%s\n' "$*" >>"$OUT/guest.log"; }
USER_NAME=saman

if [[ ! -f /var/lib/simurvan-shot/installed ]]; then
    # The root filesystem is the pinned aarch64 copy (ADR 0016,
    # packaging/aarch64-rootfs.sh): pacman reads [simurvan],
    # [simurvan-core] and [simurvan-extra] only (ADR 0018), all signed with
    # Simurvan's key, which the simurvan-keyring package trusts. No kernel
    # package is in it: the VM boots the host's kernel.
    pacman-key --init >/dev/null 2>&1
    pacman-key --populate simurvan >/dev/null 2>&1
    # pacman.conf as an installed aarch64 machine has it: the channel's
    # aarch64 release and the pinned copy's releases, nothing from Arch.
    bash /usr/share/simurvan/bin/pacman-repo /etc/pacman.conf >>"$OUT/pacman.log" 2>&1
    ok=0
    for _ in 1 2 3; do
        if pacman -Syu --noconfirm --needed hyprland quickshell qt6-svg qt6-wayland foot mako grim \
            inter-font ttf-jetbrains-mono noto-fonts mesa wl-clipboard power-profiles-daemon \
            hypridle hyprsunset libnotify git >>"$OUT/pacman.log" 2>&1; then ok=1; break; fi
        sleep 15
    done
    ((ok)) || { log "pacman failed"; sync; systemctl poweroff; exit 1; }
    log "installed: $(pacman -Q hyprland quickshell | tr '\n' ' ')"

    useradd -m -G wheel,video,input -s /bin/bash "$USER_NAME"
    passwd -d "$USER_NAME" >/dev/null
    # What simurvan-install does after archinstall.
    cp -rT /root/shot/rootfs /
    fc-cache -f >/dev/null
    systemctl enable --now power-profiles-daemon >/dev/null 2>&1
    runuser -l "$USER_NAME" -c 'SIMURVAN_THEME=porcelain /usr/share/simurvan/bin/setup-user' >>"$OUT/guest.log" 2>&1
    # The example system.toml has the project ~/code/simurvan: give it a
    # repository with a change, so the island shows a branch and a count.
    runuser -l "$USER_NAME" -c 'mkdir -p ~/code/simurvan && cd ~/code/simurvan && git init -q -b main &&
        echo "# Simurvan" >README.md && git add README.md &&
        git -c user.name=Saman -c user.email=s@example.org commit -qm init && echo wip >>README.md && touch notes.md'
    # This VM has no greetd: its autologin on tty1 starts the desktop, by
    # a line of its own (setup-user writes none, ADR 0056).
    cat >>"/home/$USER_NAME/.bash_profile" <<'PROFILE'

# VM screenshot run (tests/e2e/shot-guest.sh): start the desktop on tty1; not part of simurvan.
if [[ -z ${WAYLAND_DISPLAY:-} && ${XDG_VTNR:-0} -eq 1 ]] && command -v start-hyprland >/dev/null; then
    exec start-hyprland
fi
PROFILE
    chown "$USER_NAME:" "/home/$USER_NAME/.bash_profile"
    install -m755 /root/shot/shots.sh "/home/$USER_NAME/.config/hypr/shots.sh"
    chown "$USER_NAME:" "/home/$USER_NAME/.config/hypr/shots.sh"
    cat >>"/home/$USER_NAME/.config/hypr/user.lua" <<'LUA'

-- VM screenshot run (tests/e2e/shots.sh); not part of simurvan.
hl.on("hyprland.start", function()
    hl.exec_cmd("sh ~/.config/hypr/shots.sh")
end)
LUA
    install -d /etc/systemd/system/getty@tty1.service.d
    cat >/etc/systemd/system/getty@tty1.service.d/autologin.conf <<EOF2
[Service]
ExecStart=
ExecStart=-/sbin/agetty -o '-p -f -- \\\\u' --noclear --autologin $USER_NAME %I \$TERM
EOF2
    mkdir -p /var/lib/simurvan-shot && touch /var/lib/simurvan-shot/installed
    log "set up; logging $USER_NAME in on tty1"
    systemctl daemon-reload
    systemctl restart getty@tty1
fi

# Wait for the screenshots (software rendering in an emulated CPU is slow).
for _ in $(seq 1 720); do
    [[ -f /tmp/simurvan-shots/done ]] && break
    sleep 10
done
cp /tmp/simurvan-shots/*.png "$OUT/" 2>/dev/null
cp /tmp/simurvan-shots/*.log "$OUT/" 2>/dev/null
cp /run/user/*/hypr/*/hyprland.log "$OUT/hyprland.log" 2>/dev/null
journalctl -b --no-pager >"$OUT/journal.log" 2>&1
log "copied: $(find "$OUT" -maxdepth 1 -type f -printf '%f ')"
sync
systemctl poweroff
