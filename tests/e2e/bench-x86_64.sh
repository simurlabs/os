#!/usr/bin/env bash
# The login bench (.github/workflows/login-bench.yml): how fast each of a
# few builds of Simurvan goes from power-on to the login screen and from
# Return on it to the desktop, measured the same way on the same machine.
#
#   tests/e2e/bench-x86_64.sh install WORK NAME ISO
#       installs NAME's ISO unattended once (bench-live.sh) onto
#       WORK/NAME.qcow2, the bench's guest on it (bench-guest.sh)
#   tests/e2e/bench-x86_64.sh run WORK BOOTS NAME...
#       boots each NAME's installed disk BOOTS times, interleaved: round r
#       boots every NAME once, starting one further along the list each
#       round, so that neither the order nor the runner's drift over the
#       run favours one side. Each boot: QEMU's screen every 0.1 s from
#       power-on (qmp_shots.py, check_handoff.py's kinds) to 2 s past the
#       desktop, the password typed once the guest says the login screen is
#       up, the guest's E2E-BENCH line; one row a metric in
#       WORK/bench.tsv (side, boot, metric, value):
#         screen_greeter   power-on (QEMU's start) -> the first screen that
#                          is the login screen's picture, ms (firmware,
#                          loader and kernel included, as a person sees it)
#         screen_desktop   Return typed -> the first light screen (the
#                          desktop showing through the cover's fade), ms
#         and every key of the guest's E2E-BENCH line (bench-guest.sh)
#         and of its E2E-PRESSURE line (pressure.sh, ADR 0394: the app
#         under memory pressure stopped, by whom, and the desktop's round
#         trips before and during)
#       Boot 1 of each side is its first boot (the installer's first-boot
#       work, cold caches): kept, and marked first=1; the summary
#       (bench_stats.py) reads the later boots.
#
# The VM is the ISO E2E's (q35, OVMF, KVM with the host's CPU, 2 vCPU,
# 4 GiB, QEMU's standard VGA, a virtio disk). WORK/cpu.tsv says the runner's
# CPU (tests/ci/host-cpu.sh): numbers of different CPU classes are never
# compared.
#
# Needs qemu-system-x86 qemu-utils ovmf libarchive-tools python3, /dev/kvm.
set -Eeuo pipefail

HERE=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=tests/e2e/host-lib.sh
source "$HERE/host-lib.sh"

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

INSTALL_TIMEOUT=${BENCH_INSTALL_TIMEOUT:-900}
BOOT_TIMEOUT=${BENCH_BOOT_TIMEOUT:-300}
E2E_PASSWORD=simurvan-e2e

code=''
for c in /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/OVMF/OVMF_CODE.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd; do
    [[ -f $c ]] && { code=$c; break; }
done

vm() { # vm NAME LOG LIMIT [qemu args...]: QEMU on NAME's disk and firmware variables
    local name=$1 log=$2 limit=$3 rc=0
    shift 3
    timeout "$limit" qemu-system-x86_64 -machine q35 "${accel[@]}" -smp 2 -m 4096 \
        -qmp "unix:$WORK/qmp.sock,server,nowait" \
        -drive "if=pflash,format=raw,readonly=on,file=$code" \
        -drive "if=pflash,format=raw,file=$WORK/$name.vars.fd" \
        -drive "file=$WORK/$name.qcow2,if=virtio,format=qcow2" \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile= \
        -display none -serial "file:$log" -no-reboot "$@" || rc=$?
    e2e_time_limit "$name" "$rc" "$limit" BENCH_TIMEOUT
    return 0
}

serve() { # serve: the guest's files on port 8000
    rm -rf -- "$WORK/www"
    mkdir -p -- "$WORK/www"
    e2e_live_script bench "$WORK/www/live.sh"
    install -m755 "$HERE/bench-guest.sh" "$WORK/www/bench-guest.sh"
    install -m755 "$HERE/pressure.sh" "$WORK/www/pressure.sh"
    install -m644 "$HERE/bench-e2e.service" "$WORK/www/bench-e2e.service"
    cat >"$WORK/www/answers" <<ANS
DISK=/dev/vda
ERASE=/dev/vda
USERNAME=saman
PASSWORD=$E2E_PASSWORD
HOSTNAME=simurvan-bench
TIMEZONE=UTC
ANS
    e2e_serve "$WORK/www" "$WORK/http.log" || die "no HTTP server for the guest"
}

install_side() { # install_side NAME ISO
    local name=$1 iso=$2 label t0=$SECONDS
    [[ $name =~ ^[a-z0-9][a-z0-9-]*$ ]] || die "a side's name is lower-case letters, digits and -: '$name'"
    [[ -f $iso ]] || die "no ISO at $iso"
    label=$(blkid -o value -s LABEL -- "$iso")
    [[ -n $label ]] || die "cannot read the ISO label of $iso"
    rm -rf -- "$WORK/iso"
    mkdir -p -- "$WORK/iso"
    bsdtar -xf "$iso" -C "$WORK/iso" arch/boot/x86_64/vmlinuz-linux arch/boot/x86_64/initramfs-linux.img
    serve
    rm -f -- "$WORK/$name.qcow2"
    qemu-img create -q -f qcow2 "$WORK/$name.qcow2" 30G
    cp -- "${code/CODE/VARS}" "$WORK/$name.vars.fd"
    say "$name: installing $(basename -- "$iso") (serial log: $WORK/$name-install.log)"
    vm "$name" "$WORK/$name-install.log" "$INSTALL_TIMEOUT" -cdrom "$iso" \
        -kernel "$WORK/iso/arch/boot/x86_64/vmlinuz-linux" \
        -initrd "$WORK/iso/arch/boot/x86_64/initramfs-linux.img" \
        -append "archisobasedir=arch archisolabel=$label script=http://10.0.2.2:8000/live.sh console=ttyS0,115200"
    rm -rf -- "$WORK/iso"
    grep -a 'BENCH-E2E' "$WORK/$name-install.log" || true
    grep -aq 'BENCH-E2E: INSTALL-DONE' "$WORK/$name-install.log" || die "$name: the install did not finish"
    ! grep -aq 'BENCH-E2E: FAIL' "$WORK/$name-install.log" || die "$name: a step on the live ISO failed"
    say "$name: installed in $((SECONDS - t0)) s"
}

boot_side() { # boot_side NAME N: one timed boot; its rows into bench.tsv
    local name=$1 n=$2 log tsv shooter line screens
    log=$WORK/$name-boot$n.log
    tsv=$WORK/$name-boot$n.tsv
    rm -f -- "$WORK/qmp.sock" "$tsv"
    mkdir -p -- "$WORK/shots"
    # Screens only for the watch (raw, every 0.1 s); no periodic PNG.
    QMP_WATCH=$tsv QMP_WATCH_UNTIL=E2E-DESKTOP-SHOWN QMP_WATCH_MARKS=E2E-GREETER-READY QMP_WATCH_TAIL=2 QMP_WATCH_LIMIT=180 \
        QMP_LAYOUT=us python3 "$HERE/qmp_shots.py" "$WORK/qmp.sock" "$WORK/shots" "$name-boot$n" 3600 \
        "$log" E2E-GREETER-READY "$E2E_PASSWORD" &
    shooter=$!
    vm "$name" "$log" "$BOOT_TIMEOUT"
    wait "$shooter" 2>/dev/null || true
    line=$(tr -d '\r' <"$log" | grep -a -m1 'E2E: E2E-BENCH ' | sed 's/^.*E2E: E2E-BENCH //' || true)
    # ADR 0394: the memory pressure step after the timed login, its words
    # as numbers for the table (who stopped the app: 1 systemd-oomd,
    # 2 the kernel, 0 nobody; the desktop: 1 alive, 0 lost).
    local press
    press=$(tr -d '\r' <"$log" | grep -a -m1 'E2E: E2E-PRESSURE ' | sed 's/^.*E2E: E2E-PRESSURE PRESSURE //' || true)
    say "$name boot $n pressure: ${press:-no E2E-PRESSURE line}"
    press=$(sed -e 's/p_killer=oomd/p_killer=1/; s/p_killer=kernel/p_killer=2/; s/p_killer=none/p_killer=0/' \
        -e 's/p_desktop=alive/p_desktop=1/; s/p_desktop=lost/p_desktop=0/' <<<"$press")
    line+=" $press"
    screens=$(python3 "$HERE/bench_screens.py" "$tsv" 2>&1 || true)
    say "$name boot $n: ${line:-no E2E-BENCH line} | screens: $screens"
    local first=0
    ((n == 1)) && first=1
    local kv k v
    for kv in $line $screens; do
        k=${kv%%=*} v=${kv#*=}
        [[ $k == boot || $kv != *=* ]] && continue
        printf '%s\t%s\t%s\t%s\t%s\n' "$name" "$n" "$first" "$k" "$v" >>"$WORK/bench.tsv"
    done
}

cmd=${1:-}
case $cmd in
    install)
        (($# == 4)) || die "usage: bench-x86_64.sh install WORK NAME ISO"
        WORK=$2
        mkdir -p -- "$WORK"
        WORK=$(realpath -- "$WORK")
        [[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
        e2e_accel
        install_side "$3" "$(realpath -- "$4")"
        ;;
    run)
        (($# >= 4)) || die "usage: bench-x86_64.sh run WORK BOOTS NAME..."
        WORK=$(realpath -- "$2")
        boots=$3
        shift 3
        sides=("$@")
        [[ $boots =~ ^[1-9][0-9]*$ ]] || die "BOOTS is a count: '$boots'"
        [[ -n $code ]] || die "no OVMF firmware found (install ovmf)"
        for s in "${sides[@]}"; do
            [[ -f $WORK/$s.qcow2 ]] || die "$s is not installed in $WORK (bench-x86_64.sh install)"
        done
        e2e_accel
        bash "$HERE/../ci/host-cpu.sh" >"$WORK/cpu.tsv" || true
        say "this runner's CPU: $(cut -f2- "$WORK/cpu.tsv" | tr '\t' ' ')"
        printf 'side\tboot\tfirst\tmetric\tvalue\n' >"$WORK/bench.tsv"
        k=${#sides[@]}
        for r in $(seq 1 "$boots"); do
            for i in $(seq 0 $((k - 1))); do
                s=${sides[$(((i + r - 1) % k))]}
                boot_side "$s" "$r"
            done
        done
        python3 "$HERE/bench_stats.py" "$WORK/bench.tsv" "$WORK/cpu.tsv" | tee "$WORK/summary.md"
        ;;
    *) die "usage: bench-x86_64.sh install WORK NAME ISO | run WORK BOOTS NAME..." ;;
esac
