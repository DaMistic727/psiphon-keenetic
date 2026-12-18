#!/bin/sh
# Fake psiphon-tunnel-core: stays alive and exits promptly on SIGTERM.
# Its command line contains the path it was executed from, which is what the
# production scripts validate via cmd_matches().

# shellcheck disable=SC2329  # trap handler is invoked by signal
_sleep_pid=""

on_term() {
    if [ -n "$_sleep_pid" ]; then
        kill "$_sleep_pid" 2>/dev/null || true
    fi
    exit 0
}

trap on_term TERM INT
trap '' HUP

while :; do
    sleep 60 &
    _sleep_pid=$!
    wait "$_sleep_pid" 2>/dev/null || true
    _sleep_pid=""
done
