#!/usr/bin/env bash
# Fonts Simurvan uses that are not in the Arch repositories, from their
# upstream releases, checksum-pinned, unmodified, with their licenses:
#   Vazirmatn (OFL-1.1): Persian and Arabic script in the shell.
#   Libron (OFL-1.1, Reserved Font Name "Libron"), the hinted desktop
#   build: the name Simurvan on the login screen (ADR 0014).
#
#   iso/fetch-fonts.sh FONTS_DIR      e.g. .../usr/local/share/fonts
#
# Used by iso/build.sh (the ISO copies them into the new system) and by CI
# (the login screen screenshot).
set -Eeuo pipefail
shopt -s inherit_errexit

readonly VAZIRMATN_URL=https://github.com/rastikerdar/vazirmatn/releases/download/v33.003/vazirmatn-v33.003.zip
readonly VAZIRMATN_SHA256=0a9afd41967e6f57096a56a181a23f81a2b999b62f1f2a4e4b26736580854fdb
readonly LIBRON_URL=https://github.com/nicoverbruggen/libron/releases/download/v0.32/Libron_H.zip
readonly LIBRON_SHA256=ce7baee585dafccb64a443c226faec7ff359c5a0adb6a9a7141e120446deeaa6
readonly LIBRON_LICENSE_URL=https://raw.githubusercontent.com/nicoverbruggen/libron/v0.32/LICENSE
readonly LIBRON_LICENSE_SHA256=bc596e272be47691f70c090bca17a8b6e58bd021baada8be18510beceed6cfbd

die() { printf 'fetch-fonts: %s\n' "$*" >&2; exit 1; }
DEST=${1:?FONTS_DIR}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

fetch() { # fetch URL SHA256 FILE
    # About a minute of tries for any error: a release host answering 503
    # for a moment must not stop the build (ADR 0343).
    curl -fsSL --retry 6 --retry-delay 10 --retry-all-errors --connect-timeout 20 -o "$3" "$1"
    echo "$2  $3" | sha256sum -c --quiet - || die "checksum mismatch: $1"
}

fetch "$VAZIRMATN_URL" "$VAZIRMATN_SHA256" "$tmp/vazirmatn.zip"
install -d "$DEST/vazirmatn"
bsdtar -xf "$tmp/vazirmatn.zip" -C "$tmp" 'fonts/ttf/*.ttf' OFL.txt
install -m644 "$tmp"/fonts/ttf/*.ttf "$tmp/OFL.txt" "$DEST/vazirmatn/"

fetch "$LIBRON_URL" "$LIBRON_SHA256" "$tmp/libron.zip"
fetch "$LIBRON_LICENSE_URL" "$LIBRON_LICENSE_SHA256" "$tmp/libron-LICENSE"
install -d "$DEST/libron"
bsdtar -xf "$tmp/libron.zip" -C "$tmp" 'Libron_H-*.ttf'
[[ -f $tmp/Libron_H-Regular.ttf ]] || die "Libron_H-Regular.ttf is not in $LIBRON_URL"
install -m644 "$tmp"/Libron_H-*.ttf "$DEST/libron/"
install -m644 "$tmp/libron-LICENSE" "$DEST/libron/LICENSE"
