#!/usr/bin/env bash
# shellcheck disable=SC2034
# archiso profile for the Simurvan live/installer ISO.
# Based on archiso's releng profile (tested with archiso 92); build.sh copies
# releng, replaces its boot entries with efiboot/ and syslinux/ here (ADR
# 0026) and overlays airootfs/ on top of it.

iso_name="simurvan"
iso_label="SIMURVAN_$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y%m)"
iso_publisher="Simurvan <https://github.com/simurlabs/os>"
iso_application="Simurvan installer"
iso_version="$(date --date="@${SOURCE_DATE_EPOCH:-$(date +%s)}" +%Y.%m.%d)"
install_dir="arch"
buildmodes=('iso')
bootmodes=('bios.syslinux'
           'uefi.systemd-boot')
arch="x86_64"
pacman_conf="pacman.conf"
airootfs_image_type="squashfs"
airootfs_image_tool_options=('-comp' 'xz' '-Xbcj' 'x86' '-b' '1M' '-Xdict-size' '1M')
file_permissions=(
  ["/etc/shadow"]="0:0:400"
  ["/root"]="0:0:750"
  ["/root/.automated_script.sh"]="0:0:755"
  ["/root/.gnupg"]="0:0:700"
  ["/usr/local/bin/choose-mirror"]="0:0:755"
  ["/usr/local/bin/livecd-sound"]="0:0:755"
  ["/usr/local/bin/simurvan-install"]="0:0:755"
  ["/usr/local/bin/simurvan-installer"]="0:0:755"
  ["/usr/local/lib/simurvan/boot-screen"]="0:0:755"
  ["/usr/local/lib/simurvan/console-text"]="0:0:755"
  ["/usr/local/lib/simurvan/live-identity"]="0:0:755"
  ["/usr/local/lib/simurvan/netcheck"]="0:0:755"
  ["/usr/share/simurvan/bin/console-font"]="0:0:755"
  ["/usr/share/simurvan/bin/console-night"]="0:0:755"
)
