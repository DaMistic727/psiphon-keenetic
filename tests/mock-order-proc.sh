#!/bin/sh
# Mock long-running process used to observe init start/stop ordering.
# Copied over psiphon-supervisor or psiphon-watchdogd in a temp root.

NAME=$(basename "$0")
ORDER="${ORDER_FILE:?ORDER_FILE is not set}"
ROOT="${PSIPHON_ROOT:?PSIPHON_ROOT is not set}"
RUN_DIR="$ROOT/tmp/psiphon/run"

case "$NAME" in
    psiphon-watchdogd)
        PID_FILE="$RUN_DIR/watchdogd.pid"
        LOCK_DIR="$RUN_DIR/watchdog.lock"
        mkdir -p "$LOCK_DIR" 2>/dev/null || true
        printf '%s\n' "$$" > "$LOCK_DIR/pid" 2>/dev/null || true
        ;;
    *)
        PID_FILE="$RUN_DIR/supervisor.pid"
        LOCK_DIR=""
        ;;
esac

printf '%s\n' "$NAME-start" >> "$ORDER"

_sleep_pid=""
# shellcheck disable=SC2329  # trap handler is invoked by signal
on_stop() {
    printf '%s\n' "$NAME-stop" >> "$ORDER"
    if [ -n "$_sleep_pid" ]; then
        kill "$_sleep_pid" 2>/dev/null || true
    fi
    if [ -n "$LOCK_DIR" ]; then
        rm -rf "$LOCK_DIR"
    fi
    rm -f "$PID_FILE"
    exit 0
}

trap on_stop TERM INT
trap '' HUP
printf '%s\n' "$$" > "$PID_FILE"

while :; do
    sleep 60 &
    _sleep_pid=$!
    wait "$_sleep_pid" 2>/dev/null || true
    _sleep_pid=""
done
