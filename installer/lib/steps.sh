# shellcheck shell=bash
# A tiny resumable step runner.
#
# Each step is a function. Completed steps are recorded in a state file, so a
# run that was interrupted resumes where it stopped and a finished install is
# a no-op. Steps must also be idempotent on their own: the state file is an
# optimisation, never the only guard.

: "${SIMURVAN_STATE_DIR:=${XDG_STATE_HOME:-$HOME/.local/state}/simurvan}"
SIMURVAN_STATE_FILE="$SIMURVAN_STATE_DIR/install.done"
: "${DRY_RUN:=0}"

step_is_done() {
    [[ -f $SIMURVAN_STATE_FILE ]] && grep -qxF -- "$1" "$SIMURVAN_STATE_FILE"
}

step_mark_done() {
    mkdir -p -- "$SIMURVAN_STATE_DIR"
    printf '%s\n' "$1" >>"$SIMURVAN_STATE_FILE"
}

# run_step <id> <function> <description>
run_step() {
    local id=$1 fn=$2 desc=$3
    if step_is_done "$id"; then
        log_dim "skip  $id ($desc): already done"
        return 0
    fi
    # A dry run runs the step too: every change goes through run (and
    # replace_fstab), which only prints it, so the person sees each command
    # the step would run, not just its name (audit SH-L3). Nothing is
    # recorded.
    if ((DRY_RUN)); then
        log_info "would run: $id: $desc"
        if ! step_isolated "$fn"; then
            log_err "$id would fail; fix the problem before installing"
            return 1
        fi
        return 0
    fi
    log_info "$id: $desc"
    if ! step_isolated "$fn"; then
        log_err "$id failed; fix the problem and run the installer again to resume"
        return 1
    fi
    step_mark_done "$id"
    log_ok "$id"
}

# The variables a step may read from the installer (only those set).
STEP_VARS=(DRY_RUN ASSUME_YES INSTALLER_DIR VERSION SIMURVAN_STATE_DIR SIMURVAN_STATE_FILE
    SIMURVAN_ROOT _C_RESET _C_DIM _C_RED _C_YEL _C_GRN _C_BLU)

# step_isolated <function>: the step in a bash of its own, with errexit on,
# so its first failing command ends it and fails it. Never "$fn" in this
# shell: bash ignores errexit in any function run as part of a condition
# (if, !, &&, ||), `set -e` inside it included, and a subshell or a
# background job inherits that, so `if ! "$fn"` let a failed mount pass
# unseen and the step was recorded as done (audit SH-H2). A new process
# starts with errexit honoured. It gets every function and the variables
# above; it can change nothing in this shell, and a step needs nothing
# back: what it did is on the machine, and in install.done once it is done.
step_isolated() {
    local fn=$1 v vars=''
    for v in "${STEP_VARS[@]}"; do
        [[ -v $v ]] && vars+="$(declare -p -- "$v")"$'\n'
    done
    bash -c "$(declare -f)
$vars
set -Eeuo pipefail
shopt -s inherit_errexit
trap 'log_err \"\$BASH_COMMAND failed (exit \$?)\"' ERR
\"\$1\"" step-isolated "$fn"
}

# ask_sudo CMD...: true when CMD, run as root, succeeds; a question a step
# asks that changes nothing (is there a snapper config?), its output
# discarded. A dry run never asks for a password (sudo -n): without one
# cached the answer is "no", and the dry run says so, then shows the steps
# for that answer.
ask_sudo() {
    if ((DRY_RUN)); then
        sudo -n "$@" >/dev/null 2>&1 && return 0
        sudo -n true >/dev/null 2>&1 ||
            log_dim "(dry run: \`$*\` needs sudo's password; shown as if it answered no)"
        return 1
    fi
    sudo "$@" >/dev/null 2>&1
}

# scratch_dir: a new directory for a step's files; in a dry run only its
# name, so a dry run leaves nothing behind.
scratch_dir() {
    if ((DRY_RUN)); then
        printf '%s\n' "${TMPDIR:-/tmp}/tmp.XXXXXXXXXX"
        return 0
    fi
    mktemp -d
}

# Run a command, or print it in dry-run mode.
run() {
    if ((DRY_RUN)); then
        log_dim "\$ $*"
        return 0
    fi
    "$@"
}
