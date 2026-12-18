#!/bin/sh
# Mock psiphon-watchdog (core check) for watchdogd scheduler tests.
# Logs its arguments and writes watchdog.state based on $MOCK_CORE_DIR/conf.

DIR="${MOCK_CORE_DIR:-}"
if [ -z "$DIR" ]; then
    echo "mock-core: MOCK_CORE_DIR is not set" >&2
    exit 1
fi
ROOT="${PSIPHON_ROOT:?PSIPHON_ROOT is not set}"
STATE_DIR="$ROOT/tmp/psiphon/state"
STATE_FILE="$STATE_DIR/watchdog.state"

core_exit=0
core_state=OK
core_result=ok
core_reason=ok
core_rot_performed=0
core_rot_suppressed=0
core_auto_suppress=0
core_mode=quick
core_wait_sleep=1
core_no_rot_state=BACKOFF
core_no_rot_exit=1
core_no_rot_result=denied-country
core_no_rot_reason=denied-RU

mkdir -p "$DIR" "$STATE_DIR"
printf 'argc=%s argv=%s\n' "$#" "$*" >> "$DIR/calls.log"

if [ -r "$DIR/conf" ]; then
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in
            ''|'#'*) continue ;;
            *=*) ;;
            *) continue ;;
        esac
        _key=${_line%%=*}
        _val=${_line#*=}
        case "$_val" in
            \"*\") _val=${_val#\"}; _val=${_val%\"} ;;
            \'*\') _val=${_val#\'}; _val=${_val%\'} ;;
        esac
        case "$_key" in
            core_exit) core_exit=$_val ;;
            core_state) core_state=$_val ;;
            core_result) core_result=$_val ;;
            core_reason) core_reason=$_val ;;
            core_rot_performed) core_rot_performed=$_val ;;
            core_rot_suppressed) core_rot_suppressed=$_val ;;
            core_auto_suppress) core_auto_suppress=$_val ;;
            core_mode) core_mode=$_val ;;
            core_wait_sleep) core_wait_sleep=$_val ;;
            core_no_rot_state) core_no_rot_state=$_val ;;
            core_no_rot_exit) core_no_rot_exit=$_val ;;
            core_no_rot_result) core_no_rot_result=$_val ;;
            core_no_rot_reason) core_no_rot_reason=$_val ;;
            *) ;;
        esac
    done < "$DIR/conf"
fi

_no_rot=0
for _arg in "$@"; do
    if [ "$_arg" = "--no-rotate" ]; then
        _no_rot=1
    fi
done

if [ "$_no_rot" = "1" ] && [ "$core_auto_suppress" = "1" ]; then
    core_rot_performed=0
    core_rot_suppressed=1
    core_state=$core_no_rot_state
    core_exit=$core_no_rot_exit
    core_result=$core_no_rot_result
    core_reason=$core_no_rot_reason
fi

_now=$(date +%s)
_state_tmp="$STATE_FILE.tmp.$$"
{
    printf 'state=%s\n' "$core_state"
    printf 'last_result=%s\n' "$core_result"
    printf 'last_reason=%s\n' "$core_reason"
    printf 'last_check=%s\n' "$_now"
    printf 'last_success=1000000000\n'
    printf 'last_exit_ip=203.0.113.50\n'
    printf 'last_country=NL\n'
    printf 'last_google_country=NL\n'
    printf 'last_google_check=0\n'
    printf 'slow_fail_count=0\n'
    printf 'generation=1\n'
    printf 'rotation_performed=%s\n' "$core_rot_performed"
    printf 'rotation_suppressed=%s\n' "$core_rot_suppressed"
    printf 'last_rotation_at=0\n'
    printf 'last_wan_ok=0\n'
    printf 'updated=%s\n' "$_now"
} > "$_state_tmp" && mv -f "$_state_tmp" "$STATE_FILE"

if [ "$core_mode" = "wait" ]; then
    _sleep_pid=""
    # shellcheck disable=SC2329  # trap handler is invoked by signal
    on_term() {
        : > "$DIR/terminated.marker"
        if [ -n "$_sleep_pid" ]; then
            kill "$_sleep_pid" 2>/dev/null || true
        fi
        exit 143
    }
    trap on_term TERM INT
    : > "$DIR/started.marker"
    while :; do
        sleep "$core_wait_sleep" &
        _sleep_pid=$!
        wait "$_sleep_pid" 2>/dev/null || true
        _sleep_pid=""
    done
fi

exit "$core_exit"
