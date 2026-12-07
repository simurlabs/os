# shellcheck shell=sh
# What the guest of the hardware harness (ADR 0068) is, as Linux reads it:
# the facts check.py holds against the machine file's claims. Plain POSIX
# sh, so the installed system's bash (hardware-guest.sh) and a bare
# busybox guest run the same lines. Sourced; defines two functions.
#
#   hw_identity DIR   writes into DIR:
#     dmi.txt     FIELD<TAB>VALUE for each /sys/class/dmi/id field the
#                 harness can claim that is there
#     cpuinfo.txt /proc/cpuinfo
#     pci.txt     SLOT VENDOR DEVICE CLASS SUBVENDOR SUBDEVICE DRIVER, one
#                 line per function of /sys/bus/pci/devices (sysfs's own
#                 0x-hex words; DRIVER is - when none is bound)
#     acpi.txt    each ACPI hardware id of /sys/bus/acpi/devices, once,
#                 sorted
#     power.txt   NAME<TAB>TYPE<TAB>SCOPE<TAB>STATUS<TAB>CAPACITY, one
#                 line per /sys/class/power_supply entry (- for a
#                 missing file; a status can have a space: Not charging)
#
#   hw_port NAME      the device of the virtio-serial port QEMU named NAME
#                     (/dev/vportNpM), read from sysfs: with or without
#                     udev's /dev/virtio-ports/NAME link; nothing and status
#                     1 when there is none
#
# HW_ROOT, empty by default, is put in front of every /sys, /proc and /dev
# path read (tests/hardware_harness_test.sh lays a machine out under one);
# what is printed is the guest's own path.

hw_identity() {
    _d=$1
    mkdir -p "$_d" || return 1
    : >"$_d/dmi.txt"
    for _f in sys_vendor product_name product_version product_family product_sku board_vendor board_name board_version; do
        [ -r "${HW_ROOT:-}/sys/class/dmi/id/$_f" ] || continue
        printf '%s\t%s\n' "$_f" "$(cat "${HW_ROOT:-}/sys/class/dmi/id/$_f")" >>"$_d/dmi.txt"
    done
    cat "${HW_ROOT:-}/proc/cpuinfo" >"$_d/cpuinfo.txt"
    : >"$_d/pci.txt"
    for _p in "${HW_ROOT:-}"/sys/bus/pci/devices/*; do
        [ -e "$_p/vendor" ] || continue
        _drv=-
        [ -e "$_p/driver" ] && _drv=$(basename "$(readlink "$_p/driver")")
        printf '%s %s %s %s %s %s %s\n' "$(basename "$_p")" "$(cat "$_p/vendor")" "$(cat "$_p/device")" \
            "$(cat "$_p/class")" "$(cat "$_p/subsystem_vendor")" "$(cat "$_p/subsystem_device")" "$_drv" >>"$_d/pci.txt"
    done
    for _a in "${HW_ROOT:-}"/sys/bus/acpi/devices/*/hid; do
        [ -r "$_a" ] && cat "$_a"
    done | sort -u >"$_d/acpi.txt"
    : >"$_d/power.txt"
    for _s in "${HW_ROOT:-}"/sys/class/power_supply/*; do
        [ -d "$_s" ] || continue
        _v1=- _v2=- _v3=- _v4=-
        [ -r "$_s/type" ] && _v1=$(cat "$_s/type")
        [ -r "$_s/scope" ] && _v2=$(cat "$_s/scope")
        [ -r "$_s/status" ] && _v3=$(cat "$_s/status")
        [ -r "$_s/capacity" ] && _v4=$(cat "$_s/capacity")
        printf '%s\t%s\t%s\t%s\t%s\n' "$(basename "$_s")" "$_v1" "$_v2" "$_v3" "$_v4" >>"$_d/power.txt"
    done
    unset _d _f _p _drv _a _s _v1 _v2 _v3 _v4
}

hw_port() {
    for _n in "${HW_ROOT:-}"/sys/class/virtio-ports/*/name; do
        if [ -r "$_n" ] && [ "$(cat "$_n")" = "$1" ] && [ -c "${HW_ROOT:-}/dev/$(basename "${_n%/name}")" ]; then
            printf '/dev/%s\n' "$(basename "${_n%/name}")"
            unset _n
            return 0
        fi
    done
    unset _n
    return 1
}
