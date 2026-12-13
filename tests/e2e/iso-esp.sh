# shellcheck shell=bash
# The ISO's EFI system partition (its El Torito UEFI image, what OVMF
# starts from a CD), for the ISO end-to-end tests. Sourced; needs sfdisk,
# mtools and python3, and MTOOLS_SKIP_CHECK=1.

# Limine's hash chain (ADR 0147): limine_b2, limine_enrolled.
# shellcheck source=iso/limine-hash.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/../.." && pwd)/iso/limine-hash.sh"

# esp_enroll EFI HASH: what `limine enroll-config EFI HASH` does (host/
# limine.c of the pinned 12.11.1: the 128 bytes after its marker become
# HASH), for runners without the pinned limine program. Only for the
# tests: the ISO is enrolled by the package's own program (iso/limine-iso.sh),
# and tests/iso_limine_test.sh and tests/limine/hash-probe.sh hold this to it.
esp_enroll() {
    local at
    [[ $2 =~ ^[0-9a-fA-F]{128}$ ]] || { printf 'error: not a BLAKE2b: %s\n' "$2" >&2; return 1; }
    at=$(limine_b2_at "$1") || { printf 'error: %s has no config hash to enroll into\n' "$1" >&2; return 1; }
    printf '%s' "$2" | dd of="$1" bs=1 seek="$at" conv=notrunc status=none
}

# The ESP of ISO as an mtools image spec (ISO@@OFFSET).
esp_of() {
    local off
    off=$(sfdisk -J -- "$1" | python3 -c '
import json, sys
t = json.load(sys.stdin)["partitiontable"]
for p in t["partitions"]:
    if p["type"].lower() in ("ef", "c12a7328-f81f-11d2-ba4b-00a0c93ec93b"):
        print(p["start"] * t.get("sectorsize", 512)); break')
    [[ -n $off ]] || { printf 'error: no EFI system partition in %s\n' "$1" >&2; return 1; }
    printf '%s@@%s' "$1" "$off"
}

# esp_add_options ISO WORDS: append WORDS to the command line of the ISO's
# Simurvan entry, in the ESP's limine.conf, the copy Limine reads (ADR 0021,
# amendment of 2026-12-01). The ISO's menu is hidden (ADR 0026), so the
# tests put their boot parameters (script=, a serial console) here instead
# of typing them at the menu. The config's hash is enrolled in the ESP's
# Limine binaries (ADR 0147), so they are enrolled again with the edited
# config's: an ISO under test boots its own Limine, kernel and initramfs,
# with every file hash still checked. Only the copy in the ESP changes; the
# ISO's tree (what the medium's manifest covers) keeps the build's.
esp_add_options() {
    local esp conf h bin bins=0
    esp=$(esp_of "$1") || return 1
    conf=$(mktemp)
    if ! { mtype -i "$esp" ::/EFI/BOOT/limine.conf >"$conf" &&
        awk -v add="$2" '
            /^\/Simurvan$/ { f = 1; print; next }
            /^\// { f = 0 }
            f && /^    cmdline: / { sub(/[[:space:]]*$/, ""); $0 = $0 " " add; n++ }
            { print }
            END { exit n == 1 ? 0 : 1 }' "$conf" >"$conf.new" &&
        h=$(limine_b2 "$conf.new") &&
        mcopy -o -i "$esp" "$conf.new" ::/EFI/BOOT/limine.conf; }; then
        printf 'error: cannot add boot options to the Simurvan entry of %s\n' "$1" >&2
        rm -f -- "$conf" "$conf.new"
        return 1
    fi
    while read -r bin; do
        [[ -n $bin ]] || continue
        if ! { mtype -i "$esp" "::/EFI/BOOT/$bin" >"$conf.efi" && esp_enroll "$conf.efi" "$h" &&
            mcopy -o -i "$esp" "$conf.efi" "::/EFI/BOOT/$bin"; }; then
            printf 'error: cannot enroll the edited config in EFI/BOOT/%s of %s\n' "$bin" "$1" >&2
            rm -f -- "$conf" "$conf.new" "$conf.efi"
            return 1
        fi
        bins=$((bins + 1))
    done < <(mdir -b -i "$esp" ::/EFI/BOOT 2>/dev/null | sed -n 's|^.*/||; /^[Bb][Oo][Oo][Tt].*\.[Ee][Ff][Ii]$/p')
    rm -f -- "$conf" "$conf.new" "$conf.efi"
    ((bins > 0)) || { printf 'error: no Limine binary in EFI/BOOT of %s\n' "$1" >&2; return 1; }
}
