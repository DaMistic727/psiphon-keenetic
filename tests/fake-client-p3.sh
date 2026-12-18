#!/bin/sh
# Phase 3 fake psiphon-tunnel-core: stays alive, exits promptly on SIGTERM and
# records every invocation under $P3_MOCK_CONF/core.log when configured.
# shellcheck disable=SC2329  # trap handler is invoked by signal
if [ -n "${P3_MOCK_CONF:-}" ]; then
    mkdir -p "$P3_MOCK_CONF" 2>/dev/null || true
    printf 'invoked args=%s\n' "$*" >> "$P3_MOCK_CONF/core.log" 2>/dev/null || true
fi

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
