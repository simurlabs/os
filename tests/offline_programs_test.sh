#!/usr/bin/env bash
# shellcheck disable=SC2016  # the scripts read are literal bash, $ and all
# ADR 0324: every program the installed system runs comes from a package
# the install puts on the machine from the medium, so nothing a feature
# needs is missing after an install without a network.
#
# packaging/programs.tsv names each program the shell, the simurvan
# commands, the session scripts, the desktop's keys and the system's units
# run, with its package and the listed package that brings it; this holds
# the tree to the table (tests/offline_programs.py) and checks
# iso/root-image.sh's root_programs, which holds every built root to it.
set -uo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
PASS=0 FAIL=0
check() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); else FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; fi
}
refuse() {
    local name=$1
    shift
    if "$@" >/dev/null 2>&1; then FAIL=$((FAIL + 1)) && printf 'FAIL %s\n' "$name"; else PASS=$((PASS + 1)); fi
}
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT

check "0324: every program the system runs is in packaging/programs.tsv, from a package the install lists" \
    python3 "$ROOT/tests/offline_programs.py" "$ROOT"

# Greptile on #381: the programs the real tree runs in the shapes the
# first reading missed. The screenshot and recording controls run grim,
# slurp, wl-copy and wf-recorder from single-quoted sh -c scripts, one in
# each branch of a conditional; the session runs the desktop from an
# array (run=(Hyprland), run=(start-hyprland), exec "${run[@]}").
listed() { python3 "$ROOT/tests/offline_programs.py" "$ROOT" --list | awk '{print $1}' | grep -qx -- "$1"; }
for p in grim slurp wl-copy wf-recorder; do
    check "0324 (Greptile on #381): $p, run by the capture controls' sh -c scripts, is found" listed "$p"
done
for p in Hyprland start-hyprland; do
    check "0324 (Greptile on #381): $p, run by the session from an array, is found" listed "$p"
done
check "0324 (Greptile on #381): ... and each is in the table" \
    bash -c 'for p in grim slurp wl-copy wf-recorder Hyprland start-hyprland; do grep -qP "^$p\t" "$1" || exit 1; done' _ "$ROOT/packaging/programs.tsv"

# The reading of a bash script, case by case (offline_programs.script_words).
words() { # words SCRIPT: the programs the reader finds in SCRIPT, sorted, on one line
    printf '%s' "$1" | python3 "$ROOT/tests/offline_programs.py" "$ROOT" --words
}
says_words() { [[ $(words "$1") == "$2" ]]; }
check "0324: a program in a single-quoted sh -c script" says_words 'a=$(slurp) && grim -g "$a"' "grim slurp"
check "0324: the program exec runs, past its options" says_words 'exec -a x wf-recorder -f "$1"' "wf-recorder"
check "0324: command -v names a program that is run" says_words 'command -v wf-recorder >/dev/null' "wf-recorder"
check "0324: a program held in an array run in command position, capitals kept" says_words $'run=(Hyprland)\ncommand -v start-hyprland >/dev/null && run=(start-hyprland)\nexec systemd-cat -t s -- "${run[@]}"' "Hyprland start-hyprland systemd-cat"
check "0324: an array only printed is no program" says_words $'list=(alpha beta)\nprintf "%s\\n" "${list[@]}"' ""
check "0324: a here-document's body is no program" says_words $'cat >f <<\'END\'\nNAME=x\nnot a command\nEND\nrm -f g' "cat rm"
check "0324: a multi-line awk program is one argument" says_words $'awk \'\n  END { found = 1 }\n  i += 3\n\' f' "awk"
check "0324: a case's labels are no programs" says_words $'case $x in\n    broadcom-wl-dkms | dkms) b=1 ;;\n    *) true ;;\nesac' ""
check "0324: arithmetic is no program" says_words 'if ((h / px >= 45 && w / (px / 2) >= 120)); then pick=1; fi' ""
check "0324: a \$( ) inside double quotes runs; the words around it do not" says_words 'echo "the $(date +%s) seconds" && mkdir -p "$(dirname "$1")"' "date dirname mkdir"
check "0324: a comment is no program, a # inside quotes is no comment" says_words $'# run nothing here\ngrep -c "#x" f # nothing here either' "grep"
# Graphite on #381: a program right after if, elif, while or until, or
# opening a { } group or a ( ) subshell, is in command position.
check "0324 (Graphite on #381): after if and elif" says_words $'if systemctl is-active x; then :\nelif timeout 2 busctl call y; then :; fi' "busctl systemctl timeout"
check "0324 (Graphite on #381): after while and until" says_words $'while pgrep x; do sleep 1; done\nuntil findmnt /; do :; done' "findmnt pgrep sleep"
check "0324 (Graphite on #381): opening a group or a subshell" says_words $'{ flock 9; } 9>f\n( cd / && tar -c . )' "flock tar"
check "0324 (Graphite on #381): an array's ( and a \${ } start no command" says_words $'list=(alpha beta)\nx=${HOME}' ""
check "0324: a line continued with a backslash is one command" says_words $'timeout 5 \\\n    busctl call x' "busctl timeout"

# A copy of what the check reads, to change.
copy() {
    rm -rf -- "$tmp/t"
    mkdir -p "$tmp/t"
    (cd "$ROOT" && tar -cf - shell crates system installer/packages packaging/programs.tsv) | tar -xf - -C "$tmp/t"
}
says() { # says WORD CMD...: the command fails and says WORD
    local want=$1
    shift
    ! "$@" >"$tmp/out" 2>&1 && grep -qF -- "$want" "$tmp/out"
}

copy
printf '\nProcess { command: ["lsusb", "-t"] }\n' >>"$tmp/t/shell/shell.qml"
check "0324: a program the shell runs that the table lacks is refused" \
    says "lsusb (shell/shell.qml) is run but not in" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf '\nProcess { command: ["sh", "-c", "nvme list"] }\n' >>"$tmp/t/shell/shell.qml"
check "0324 (Greptile on #381): a program in a plain double-quoted sh -c script is refused" \
    says "nvme (shell/shell.qml) is run but not in" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '1i fn more() { let _ = std::process::Command::new("nvme").status(); }' "$tmp/t/crates/simurvan-status/src/lib.rs"
check "0324: ... and one the simurvan commands run" \
    says "nvme (crates/simurvan-status/src/lib.rs) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'tidy() {\n    wipefs -n /dev/x\n}\n' >>"$tmp/t/system/usr/share/simurvan/bin/lock"
check "0324: ... and one a session script runs" \
    says "wipefs (system/usr/share/simurvan/bin/lock) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'hl.bind("SUPER + X", run("btop"))\n' >>"$tmp/t/system/usr/share/simurvan/hypr/keys.lua"
check "0324: ... and one the desktop's keys run" \
    says "btop (system/usr/share/simurvan/hypr/keys.lua) is run" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '/^ddcutil\t/s/\tddcutil$/\tddcutil-extra/' "$tmp/t/packaging/programs.tsv"
sed -i '/^ddcutil\t/s/\tddcutil\t/\tddcutil-git\t/' "$tmp/t/packaging/programs.tsv"
check "0324: a program whose package the install does not list is refused" \
    says "which the install does not list" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
sed -i '/"ddcutil",$/d' "$tmp/t/crates/simurvan-system/src/baseline.rs"
check "0324: ... so taking a package out of the install fails while a feature still runs its program" \
    says "ddcutil comes with ddcutil through ddcutil, which the install does not list" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'nvme\tnvme-cli\tbase\n' >>"$tmp/t/packaging/programs.tsv"
check "0324: a row for a program nothing runs is refused (the table stays exact)" \
    says "nvme is no longer run anywhere" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

copy
printf 'curl\tcurl\tbase\n' >>"$tmp/t/packaging/programs.tsv"
check "0324: a program twice is refused" \
    says "curl twice" python3 "$ROOT/tests/offline_programs.py" "$tmp/t"

# root_programs: every built root holds every program of the table.
# shellcheck source=../iso/root-image.sh
source "$ROOT/iso/root-image.sh"
mkdir -p "$tmp/root/usr/bin"
while IFS=$'\t' read -r prog _ _; do
    [[ -z $prog || $prog == \#* ]] && continue
    printf '#!/bin/sh\n' >"$tmp/root/usr/bin/$prog"
    chmod +x "$tmp/root/usr/bin/$prog"
done <"$ROOT/packaging/programs.tsv"
check "0324: a built root with every program passes" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/ddcutil"
check "0324: a built root without one fails and names it, its package and what brings it" \
    says "ddcutil (from ddcutil, through ddcutil) is not in the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
refuse "0324: no table, no pass" root_programs "$tmp/root" "$tmp/none.tsv"
# ADR 0343: a program that is a link is read inside the built root, never
# on the machine building it: Quickshell installs qs as a link to the
# absolute /usr/bin/quickshell, which the build container does not have.
printf '#!/bin/sh\n' >"$tmp/root/usr/bin/ddcutil" && chmod +x "$tmp/root/usr/bin/ddcutil"
printf '#!/bin/sh\n' >"$tmp/root/usr/bin/quickshell" && chmod +x "$tmp/root/usr/bin/quickshell"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s /usr/bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: a program linked by an absolute path is found inside the built root" \
    env PATH=/usr/bin:/bin bash -c 'source "$1"; root_programs "$2" "$3"' _ "$ROOT/iso/root-image.sh" "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s quickshell "$tmp/root/usr/bin/qs"
check "0343: a program linked by a relative path is found inside the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s /usr/bin/no-such-program "$tmp/root/usr/bin/qs"
check "0343: a link to what the built root lacks fails, even when the building machine has it" \
    says "qs (from quickshell, through quickshell) is not in the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s /bin/sh "$tmp/root/usr/bin/qs"
check "0343: a link to a program only the building machine has fails" \
    says "qs (from quickshell, through quickshell) is not in the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s qs "$tmp/root/usr/bin/qs"
check "0343: a link that loops fails, and ends" \
    says "qs (from quickshell, through quickshell) is not in the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs"
ln -s usr/bin "$tmp/root/bin"
ln -s /bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: a link through a linked folder (/bin -> usr/bin) is read inside the built root" root_programs "$tmp/root" "$ROOT/packaging/programs.tsv"
rm -f -- "$tmp/root/usr/bin/qs" "$tmp/root/bin"
# Folders that loop, by themselves or in a pair, end too (review on #402).
ln -s bin "$tmp/root/bin"
ln -s /bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: a folder linked to itself fails, and ends" \
    timeout 10 bash -c 'source "$1"; ! root_executable "$2" /usr/bin/qs' _ "$ROOT/iso/root-image.sh" "$tmp/root"
rm -f -- "$tmp/root/bin"
ln -s b "$tmp/root/a" && ln -s a "$tmp/root/b"
rm -f -- "$tmp/root/usr/bin/qs" && ln -s /a/quickshell "$tmp/root/usr/bin/qs"
check "0343: two folders linked to each other fail, and end" \
    timeout 10 bash -c 'source "$1"; ! root_executable "$2" /usr/bin/qs' _ "$ROOT/iso/root-image.sh" "$tmp/root"
rm -f -- "$tmp/root/a" "$tmp/root/b" "$tmp/root/usr/bin/qs"
mkdir -p "$tmp/root/usr/lib/quickshell/bin" "$tmp/root/opt"
printf '#!/bin/sh\n' >"$tmp/root/usr/lib/quickshell/bin/quickshell" && chmod +x "$tmp/root/usr/lib/quickshell/bin/quickshell"
ln -s /usr/lib/quickshell "$tmp/root/opt/current"
ln -s /opt/current/bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: a linked folder above the file's own folder is read inside the built root (review on #402)" root_executable "$tmp/root" /usr/bin/qs
rm -rf -- "$tmp/root/usr/bin/qs" "$tmp/root/opt" "$tmp/root/usr/lib/quickshell"
ln -s "quickshell"$'\n' "$tmp/root/usr/bin/qs"
refuse "0343: a link whose target ends in a newline is not read as the name without it (review on #402)" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs"
printf '#!/bin/sh\n' >"$tmp/root/usr/bin/nl"$'\n' && chmod +x "$tmp/root/usr/bin/nl"$'\n'
ln -s "nl"$'\n' "$tmp/root/usr/bin/qs"
check "0343: a target whose name ends in a newline is found as it is" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs" "$tmp/root/usr/bin/nl"$'\n'
ln -s missing/../quickshell "$tmp/root/usr/bin/qs"
refuse "0343: a link through a folder that is not there fails, as the kernel says (review on #402)" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs" && ln -s quickshell/ "$tmp/root/usr/bin/qs"
refuse "0343: a file named as a folder (quickshell/) fails" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs" && ln -s ../bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: .. through a folder that is there resolves" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs"
ln -s ../../../../../usr/bin/quickshell "$tmp/root/usr/bin/qs"
check "0343: a relative link never climbs out of the built root" root_executable "$tmp/root" /usr/bin/qs
rm -f -- "$tmp/root/usr/bin/qs"
printf '#!/bin/sh\n' >"$tmp/root/usr/bin/qs" && chmod +x "$tmp/root/usr/bin/qs"
# shellcheck disable=SC2016 # the line as written in make-image.sh
check "0324: every ISO build holds its built root to the table" \
    grep -qF 'root_programs "$tgt" "$HERE/../packaging/programs.tsv" ||' "$ROOT/iso/make-image.sh"

printf 'offline programs: %d passed, %d failed\n' "$PASS" "$FAIL"
((FAIL == 0))
