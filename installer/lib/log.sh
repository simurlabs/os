# shellcheck shell=bash
# Logging helpers. Colors only when stdout is a terminal and NO_COLOR is unset.

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    _C_RESET=$'\e[0m' _C_DIM=$'\e[2m' _C_RED=$'\e[31m' _C_YEL=$'\e[33m' _C_GRN=$'\e[32m' _C_BLU=$'\e[34m'
else
    _C_RESET='' _C_DIM='' _C_RED='' _C_YEL='' _C_GRN='' _C_BLU=''
fi

log_info() { printf '%s==>%s %s\n' "$_C_BLU" "$_C_RESET" "$*"; }
log_ok()   { printf '%s ok%s %s\n' "$_C_GRN" "$_C_RESET" "$*"; }
log_warn() { printf '%swarn%s %s\n' "$_C_YEL" "$_C_RESET" "$*" >&2; }
log_err()  { printf '%sFAIL%s %s\n' "$_C_RED" "$_C_RESET" "$*" >&2; }
log_dim()  { printf '%s    %s%s\n' "$_C_DIM" "$*" "$_C_RESET"; }
