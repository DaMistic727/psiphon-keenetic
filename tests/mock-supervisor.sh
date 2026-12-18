#!/bin/sh
# Mock psiphon-supervisor for watchdog tests.
# It validates that rotate.request exists when SIGUSR1 arrives, consumes the
# request, switches the mock-curl config (optional), bumps generation and
# starts a fresh fake client.

ROOT="${PSIPHON_ROOT:?PSIPHON_ROOT is not set}"
SUP_DIR="${MOCK_SUP_DIR:?MOCK_SUP_DIR is not set}"
RUN_DIR="$ROOT/tmp/psiphon/run"
GEN="$RUN_DIR/generation"
CLIENT_PID_FILE="$RUN_DIR/client.pid"
SUP_PID_FILE="$RUN_DIR/supervisor.pid"
CLIENT_BIN="${MOCK_CLIENT_BIN:-$ROOT/opt/sbin/psiphon-tunnel-core}"
EVENTS="$SUP_DIR/events.log"
PIDS_LOG="$SUP_DIR/pids.log"

mkdir -p "$SUP_DIR" "$RUN_DIR"

log_event() {
    printf '%s\n' "$*" >> "$EVENTS"
}

write_atomic() {
    _wa_file=$1
    _wa_val=$2
    _wa_tmp="$_wa_file.tmp.$$"
    printf '%s\n' "$_wa_val" > "$_wa_tmp" && mv -f "$_wa_tmp" "$_wa_file"
}

log_event "started pid=$$"

SLEEP_PID=""

spawn_client() {
    "$CLIENT_BIN" -config mock </dev/null >/dev/null 2>&1 &
    _sc_pid=$!
    printf '%s\n' "$_sc_pid" >> "$PIDS_LOG"
    write_atomic "$CLIENT_PID_FILE" "$_sc_pid"
    log_event "client-started pid=$_sc_pid gen=$1"
}

kill_current_client() {
    _kc_pid=""
    if [ -r "$CLIENT_PID_FILE" ]; then
        IFS= read -r _kc_pid < "$CLIENT_PID_FILE" || true
    fi
    case "$_kc_pid" in
        ''|*[!0-9]*) ;;
        *) kill -TERM "$_kc_pid" 2>/dev/null || true ;;
    esac
    rm -f "$CLIENT_PID_FILE"
}

handle_rotate() {
    _hr_req=0
    if [ -f "$RUN_DIR/rotate.request" ]; then
        _hr_req=1
        rm -f "$RUN_DIR/rotate.request"
    fi
    log_event "USR1 request=$_hr_req"

    if [ -r "$SUP_DIR/after_rotate.conf" ] && [ -n "${MOCK_CURL_DIR:-}" ]; then
        _hr_tmp="$MOCK_CURL_DIR/conf.tmp.$$"
        if cp "$SUP_DIR/after_rotate.conf" "$_hr_tmp" 2>/dev/null; then
            mv -f "$_hr_tmp" "$MOCK_CURL_DIR/conf"
        else
            rm -f "$_hr_tmp"
        fi
    fi

    _hr_gen=0
    if [ -r "$GEN" ]; then
        IFS= read -r _hr_gen < "$GEN" || true
    fi
    case "$_hr_gen" in
        ''|*[!0-9]*) _hr_gen=0 ;;
    esac
    _hr_new=$((_hr_gen + 1))

    kill_current_client
    spawn_client "$_hr_new"
    write_atomic "$GEN" "$_hr_new"
    log_event "rotation-done gen=$_hr_new"
}

on_usr1() {
    if [ -n "$SLEEP_PID" ]; then
        kill "$SLEEP_PID" 2>/dev/null || true
    fi
    handle_rotate
}

on_term() {
    log_event "TERM"
    if [ -n "$SLEEP_PID" ]; then
        kill "$SLEEP_PID" 2>/dev/null || true
    fi
    kill_current_client
    exit 0
}

trap on_usr1 USR1
trap on_term TERM INT
trap '' HUP

_old_ts=$(($(date +%s) - 600))
_state_tmp="$RUN_DIR/supervisor.state.tmp.$$"
{
    printf 'state=running\n'
    printf 'generation=1\n'
    printf 'restarts=0\n'
    printf 'last_exit=\n'
    printf 'backoff=0\n'
    printf 'updated=%s\n' "$_old_ts"
} > "$_state_tmp" && mv -f "$_state_tmp" "$RUN_DIR/supervisor.state"

write_atomic "$SUP_PID_FILE" "$$"

while :; do
    sleep 60 &
    SLEEP_PID=$!
    wait "$SLEEP_PID" 2>/dev/null || true
    SLEEP_PID=""
done
