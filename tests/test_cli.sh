#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# shellcheck disable=SC2016  # intentional literal $(...) in malicious settings fixture
# Coverage: CLI status/watchdog status make no network/core calls and show
# fields/log sizes; logs; check flag/rc propagation; watchdog on/off rewrite;
# watchdog once disabled/enabled.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

core_conf_reset() {
    mkdir -p "$MOCK_CORE_DIR"
    cat > "$MOCK_CORE_DIR/conf" <<'EOF'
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
EOF
    rm -f "$MOCK_CORE_DIR/calls.log" "$MOCK_CORE_DIR/started.marker" \
        "$MOCK_CORE_DIR/terminated.marker"
}

core_conf_set() {
    printf '%s\n' "$1" >> "$MOCK_CORE_DIR/conf"
}

core_calls() {
    count_in_file "$MOCK_CORE_DIR/calls.log" "argc="
}

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

make_fake_daemon() {
    install_script "$TESTS_DIR/fake-client.sh" "$PREFIX/sbin/psiphon-watchdogd"
    "$PREFIX/sbin/psiphon-watchdogd" </dev/null >/dev/null 2>&1 &
    _mfd_pid=$!
    track_pid "$_mfd_pid"
    mkdir -p "$RUN_DIR/watchdog.lock"
    printf '%s\n' "$_mfd_pid" > "$RUN_DIR/watchdogd.pid"
    printf '%s\n' "$_mfd_pid" > "$RUN_DIR/watchdog.lock/pid"
    FAKE_DAEMON_PID=$_mfd_pid
}

# ---------------------------------------------------------------------------
# 1. psiphon status / watchdog status: no network or core calls, new fields
# ---------------------------------------------------------------------------
printf '\n--- CLI status (running) has no network/core calls and shows new fields ---\n'
reset_runtime
apply_fast_settings
install_mock_core
core_conf_reset
install_mock_supervisor
install_fake_client
seed_net_tcp loopback
curl_conf_reset
start_mock_stack
make_fake_daemon
_now=$(date +%s)
_next_run=$((_now + 200))
_backoff_until=$((_now + 120))
_hour=$((_now - _now % 3600))
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1700000000 last_success=1699999999 \
    last_exit_ip=203.0.113.9 last_country=US \
    last_google_country=US last_google_check=0 \
    slow_fail_count=2 generation=7 \
    rotation_performed=1 rotation_suppressed=0 \
    last_rotation_at=1700000001 last_wan_ok=1699999998 updated=1700000002
seed_daemon_state backoff_stage=2 backoff_until="$_backoff_until" \
    hour_start="$_hour" hour_rotations=3 next_run="$_next_run" \
    last_delay_sec=120 last_core_exit=1 last_rotation_performed=1 updated="$_now"
printf '123456789012' > "$LOG_DIR/client.log"
awk 'BEGIN { for (i = 0; i < 34; i++) printf "s" }' > "$LOG_DIR/supervisor.log"
awk 'BEGIN { for (i = 0; i < 56; i++) printf "w" }' > "$LOG_DIR/watchdog.log"
awk 'BEGIN { for (i = 0; i < 78; i++) printf "c" }' > "$LOG_DIR/client.log.1"
awk 'BEGIN { for (i = 0; i < 90; i++) printf "d" }' > "$LOG_DIR/watchdog.log.1"
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
_sup_pid=$(cat "$RUN_DIR/supervisor.pid")
_cli_pid=$(cat "$RUN_DIR/client.pid")
run_cli status
assert_rc "status exits 0 when supervisor running" 0 "$WD_RC"
_status_out=$(cat "$ROOT/out")
assert_contains "status shows service running" "$_status_out" \
    "service   : running (supervisor PID $_sup_pid)"
assert_contains "status shows client running" "$_status_out" \
    "client    : running (PID $_cli_pid)"
assert_contains "status shows watchdog enabled/mode/profile" "$_status_out" \
    "watchdog  : enabled (WATCHDOG_ENABLED=1, mode=daemon, profile=lite)"
assert_contains "status shows daemon running" "$_status_out" \
    "daemon    : watchdogd running (PID $FAKE_DAEMON_PID)"
assert_contains "status shows core state/result/reason/timestamps" "$_status_out" \
    "core      : state=OK last_result=ok last_reason=ok last_check=1700000000 last_success=1699999999"
assert_contains "status hides stale exit IP/country" "$_status_out" \
    "exit      : unverified"
assert_not_contains "status does not present stale IP as current" "$_status_out" \
    "203.0.113.9"
assert_contains "status labels unverified tunnel" "$_status_out" \
    "tunnel    : unverified"
assert_contains "status shows rotation flags/last_rotation_at" "$_status_out" \
    "rotation  : rotation_performed=1 rotation_suppressed=0 last_rotation_at=1700000001"
assert_contains "status shows daemon next_run stage/hour_rotations" "$_status_out" \
    "daemon    : next_run=$_next_run backoff_remaining="
assert_contains "status shows backoff_stage and hour_rotations" "$_status_out" \
    "backoff_stage=2 hour_rotations=3"
assert_contains "status shows log sizes in bytes" "$_status_out" \
    "logs      : client=12B supervisor=34B watchdog=56B"
assert_contains "status shows existing .1 log sizes" "$_status_out" \
    "client.log.1=78B watchdog.log.1=90B"
assert_contains "status shows listener from NET_TCP_FILE hook" "$_status_out" \
    "listener  : LISTEN on 127.0.0.1:10810"
assert_eq "status made no curl calls" "0" "$(count_calls 'call seq=')"
assert_eq "status made no core calls" "0" "$(core_calls)"

printf '\n--- psiphon watchdog status / watchdog (no arg) ---\n'
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli watchdog status
assert_rc "watchdog status exits 0" 0 "$WD_RC"
_wdst_out=$(cat "$ROOT/out")
assert_contains "watchdog status shows enabled/mode" "$_wdst_out" \
    "watchdog  : enabled (WATCHDOG_ENABLED=1, mode=daemon, profile=lite)"
assert_contains "watchdog status shows daemon running" "$_wdst_out" \
    "daemon    : watchdogd running (PID $FAKE_DAEMON_PID)"
assert_contains "watchdog status shows core summary" "$_wdst_out" \
    "core      : state=OK last_result=ok last_reason=ok"
assert_contains "watchdog status shows exit summary" "$_wdst_out" \
    "exit      : last_exit_ip=203.0.113.9 last_country=US generation=7 slow_fail_count=2"
assert_contains "watchdog status shows rotation summary" "$_wdst_out" \
    "rotation  : rotation_performed=1 rotation_suppressed=0 last_rotation_at=1700000001"
assert_contains "watchdog status shows daemon next_run/stage/hour" "$_wdst_out" \
    "daemon    : next_run=$_next_run"
assert_contains "watchdog status shows scheduler summary" "$_wdst_out" \
    "scheduler : last_delay_sec=120 last_core_exit=1 last_rotation_performed=1 updated=$_now"
assert_eq "watchdog status made no curl calls" "0" "$(count_calls 'call seq=')"
assert_eq "watchdog status made no core calls" "0" "$(core_calls)"
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli watchdog
assert_rc "watchdog with no arg exits 0" 0 "$WD_RC"
assert_file_contains "watchdog with no arg defaults to status" "$ROOT/out" \
    "core      : state=OK last_result=ok last_reason=ok"
assert_eq "watchdog default status made no curl calls" "0" "$(count_calls 'call seq=')"
assert_eq "watchdog default status made no core calls" "0" "$(core_calls)"

printf '\n--- CLI status when stopped: exit 1, no network/core calls ---\n'
reset_runtime
apply_fast_settings
install_mock_core
core_conf_reset
settings_set WATCHDOG_ENABLED 0
seed_net_tcp no
seed_core_state state=LOCAL_ERROR last_result=local-error last_reason=curl-60 \
    last_check=1700000000 last_success=1699999999 \
    last_exit_ip= last_country= generation=0 slow_fail_count=0 \
    rotation_performed=0 rotation_suppressed=0
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli status
assert_rc "status exits 1 when supervisor stopped" 1 "$WD_RC"
_stopped_out=$(cat "$ROOT/out")
assert_contains "stopped status shows service stopped" "$_stopped_out" \
    "service   : stopped"
assert_contains "stopped status shows client not running" "$_stopped_out" \
    "client    : not running"
assert_contains "stopped status shows watchdog disabled" "$_stopped_out" \
    "watchdog  : disabled (WATCHDOG_ENABLED=0, mode=daemon, profile=lite)"
assert_contains "stopped status shows daemon stopped" "$_stopped_out" \
    "daemon    : watchdogd stopped"
assert_contains "stopped status still shows core state" "$_stopped_out" \
    "core      : state=LOCAL_ERROR last_result=local-error last_reason=curl-60"
assert_contains "stopped status shows listener not open" "$_stopped_out" \
    "listener  : not open"
assert_eq "stopped status made no curl calls" "0" "$(count_calls 'call seq=')"
assert_eq "stopped status made no core calls" "0" "$(core_calls)"

# ---------------------------------------------------------------------------
# 2. psiphon logs [n]
# ---------------------------------------------------------------------------
printf '\n--- CLI logs [n] ---\n'
reset_runtime
apply_fast_settings
install_mock_core
core_conf_reset
mkdir -p "$LOG_DIR"
: > "$LOG_DIR/client.log"
: > "$LOG_DIR/watchdog.log"
_i=1
while [ "$_i" -le 10 ]; do
    printf 'CLIENT-LINE-%s\n' "$_i" >> "$LOG_DIR/client.log"
    printf 'WATCHDOG-LINE-%s\n' "$_i" >> "$LOG_DIR/watchdog.log"
    _i=$((_i + 1))
done
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli logs 3
assert_rc "logs 3 exits 0" 0 "$WD_RC"
_logs_out=$(cat "$ROOT/out")
assert_contains "logs prints client heading" "$_logs_out" \
    "==> client.log (last 3 lines): $LOG_DIR/client.log"
assert_contains "logs prints watchdog heading" "$_logs_out" \
    "==> watchdog.log (last 3 lines): $LOG_DIR/watchdog.log"
assert_contains "logs prints client last 3" "$_logs_out" "CLIENT-LINE-10"
assert_contains "logs prints watchdog last 3" "$_logs_out" "WATCHDOG-LINE-8"
assert_not_contains "logs omits client line 7" "$_logs_out" "CLIENT-LINE-7"
assert_not_contains "logs omits watchdog line 7" "$_logs_out" "WATCHDOG-LINE-7"
run_cli logs
assert_rc "logs default exits 0" 0 "$WD_RC"
assert_file_contains "logs default prints last 50 heading" "$ROOT/out" \
    "==> client.log (last 50 lines):"
assert_file_contains "logs default includes early lines" "$ROOT/out" "CLIENT-LINE-1"
rm -f "$LOG_DIR/watchdog.log"
run_cli logs 2
assert_rc "logs with missing watchdog.log exits 0" 0 "$WD_RC"
assert_file_contains "logs reports missing watchdog.log" "$ROOT/out" \
    "$LOG_DIR/watchdog.log not found"
assert_file_contains "logs still prints client tail" "$ROOT/out" "CLIENT-LINE-10"
assert_not_contains "logs 2 omits client line 8" "$(cat "$ROOT/out")" "CLIENT-LINE-8"
for _bad in 0 1001 abc; do
    run_cli logs "$_bad"
    assert_rc "logs $_bad exits 2" 2 "$WD_RC"
    assert_file_contains "logs $_bad prints error" "$ROOT/err" "1..1000"
done
assert_eq "logs made no curl calls" "0" "$(count_calls 'call seq=')"
assert_eq "logs made no core calls" "0" "$(core_calls)"

# ---------------------------------------------------------------------------
# 3. psiphon check [--rotate]
# ---------------------------------------------------------------------------
printf '\n--- CLI check flag forwarding and exit propagation ---\n'
reset_runtime
apply_fast_settings
install_mock_core
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=0
core_conf_set core_rot_suppressed=1
core_conf_set core_result=denied-country
core_conf_set core_reason=denied-RU
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli check
assert_rc "check propagates core exit 1" 1 "$WD_RC"
assert_file_contains "check default passes --no-rotate" "$MOCK_CORE_DIR/calls.log" \
    "argc=1 argv=--no-rotate"
assert_eq "check default made one core call" "1" "$(core_calls)"
assert_eq "check default state from core" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "check made no curl calls" "0" "$(count_calls 'call seq=')"

core_conf_reset
core_conf_set core_exit=3
core_conf_set core_state=LOCAL_ERROR
core_conf_set core_result=local-error
core_conf_set core_reason=curl-rc-60
core_conf_set core_rot_performed=0
core_conf_set core_rot_suppressed=0
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli check --rotate
assert_rc "check --rotate propagates core exit 3" 3 "$WD_RC"
assert_file_contains "check --rotate invokes core without flag" \
    "$MOCK_CORE_DIR/calls.log" "argc=0 argv="
assert_file_not_contains "check --rotate does not pass --no-rotate" \
    "$MOCK_CORE_DIR/calls.log" "--no-rotate"
assert_eq "check --rotate state from core" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "check --rotate made no curl calls" "0" "$(count_calls 'call seq=')"

# Manual check is allowed even when watchdog is disabled.
settings_set WATCHDOG_ENABLED 0
core_conf_reset
core_conf_set core_exit=0
core_conf_set core_state=OK
rm -f "$MOCK_CORE_DIR/calls.log"
run_cli check
assert_rc "check allowed while watchdog disabled exits 0" 0 "$WD_RC"
assert_eq "check while disabled still invoked core" "1" "$(core_calls)"
assert_file_contains "check while disabled still passes --no-rotate default" \
    "$MOCK_CORE_DIR/calls.log" "argc=1 argv=--no-rotate"

# rc 75 propagation and invalid option rejection.
core_conf_reset
core_conf_set core_exit=75
core_conf_set core_state=OK
rm -f "$MOCK_CORE_DIR/calls.log"
run_cli check
assert_rc "check propagates core exit 75" 75 "$WD_RC"
rm -f "$MOCK_CORE_DIR/calls.log"
run_cli check --bogus
assert_rc "check rejects unknown option with exit 2" 2 "$WD_RC"
assert_eq "check invalid option makes no core call" "0" "$(core_calls)"

# ---------------------------------------------------------------------------
# 4. psiphon watchdog once (disabled / enabled propagation)
# ---------------------------------------------------------------------------
printf '\n--- CLI watchdog once disabled/enabled ---\n'
reset_runtime
apply_fast_settings
install_mock_core
core_conf_reset
seed_daemon_state
settings_set WATCHDOG_ENABLED 0
rm -f "$MOCK_CORE_DIR/calls.log" "$MOCK_CURL_DIR/calls.log"
run_cli watchdog once
assert_rc "watchdog once disabled exits 1" 1 "$WD_RC"
assert_file_contains "watchdog once disabled explains" "$ROOT/err" "disabled"
assert_eq "watchdog once disabled makes no core call" "0" "$(core_calls)"

settings_set WATCHDOG_ENABLED 1
core_conf_reset
core_conf_set core_exit=4
core_conf_set core_state=STARTING
core_conf_set core_result=starting
core_conf_set core_reason=grace-30s
core_conf_set core_rot_performed=0
rm -f "$MOCK_CORE_DIR/calls.log"
run_cli watchdog once
assert_rc "watchdog once propagates watchdogd/core exit 4" 4 "$WD_RC"
assert_eq "watchdog once enabled invoked core once" "1" "$(core_calls)"
assert_file_contains "watchdog once calls core without --no-rotate when allowed" \
    "$MOCK_CORE_DIR/calls.log" "argc=0 argv="
assert_eq "watchdog once updates daemon state last_core_exit" "4" \
    "$(kv_get "$DAEMON_STATE" last_core_exit)"
assert_eq "watchdog once updates daemon state last_rotation_performed" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"

# ---------------------------------------------------------------------------
# 5. psiphon watchdog on/off: safe settings rewrite, mode 600, no source
# ---------------------------------------------------------------------------
printf '\n--- CLI watchdog on/off settings rewrite (cron mode) ---\n'
reset_runtime
install_mock_core
core_conf_reset
cat > "$SETTINGS" <<'EOF'
# leading comment
EGRESS_REGION="DE"
SOCKS_PORT=10810
# watchdog config comment
WATCHDOG_ENABLED=0
WATCHDOG_MODE=cron
WATCHDOG_PROFILE=lite
OTHER_VAR=keepme
EOF
printf 'EVIL=$(touch %s)\n' "$ROOT/evil_marker" >> "$SETTINGS"
rm -f "$ROOT/evil_marker" "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli watchdog on
assert_rc "watchdog on exits 0 in cron mode" 0 "$WD_RC"
assert_file_contains "watchdog on prints saved" "$ROOT/out" "WATCHDOG_ENABLED=1 saved"
assert_file_contains "watchdog on prints cron mode note" "$ROOT/out" "cron"
assert_eq "watchdog on preserves comments" "$(count_in_file "$SETTINGS" "# leading comment")" "1"
assert_eq "watchdog on preserves watchdog comment" \
    "$(count_in_file "$SETTINGS" "# watchdog config comment")" "1"
assert_file_contains "watchdog on preserves EGRESS_REGION" "$SETTINGS" 'EGRESS_REGION="DE"'
assert_file_contains "watchdog on preserves OTHER_VAR" "$SETTINGS" "OTHER_VAR=keepme"
assert_file_contains "watchdog on preserves unknown EVIL line" "$SETTINGS" "EVIL=\$(touch"
assert_eq "watchdog on writes one WATCHDOG_ENABLED line" \
    "$(count_in_file "$SETTINGS" "WATCHDOG_ENABLED=")" "1"
assert_eq "watchdog on sets WATCHDOG_ENABLED=1" \
    "$(count_in_file "$SETTINGS" "WATCHDOG_ENABLED=1")" "1"
assert_file_mode "settings.conf mode 600 after watchdog on" "$SETTINGS" "-rw-------"
assert_file_absent "settings file was not sourced (no evil marker)" "$ROOT/evil_marker"
assert_file_absent "cron mode watchdog on does not start daemon" "$RUN_DIR/watchdogd.pid"
assert_eq "watchdog on made no core calls" "0" "$(core_calls)"
assert_eq "watchdog on made no curl calls" "0" "$(count_calls 'call seq=')"

# status/watchdog status must still not source the EVIL line.
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli status
assert_file_absent "status does not source settings EVIL line" "$ROOT/evil_marker"
assert_eq "status after on made no core calls" "0" "$(core_calls)"
assert_eq "status after on made no curl calls" "0" "$(count_calls 'call seq=')"

rm -f "$ROOT/evil_marker" "$MOCK_CURL_DIR/calls.log" "$MOCK_CORE_DIR/calls.log"
run_cli watchdog off
assert_rc "watchdog off exits 0" 0 "$WD_RC"
assert_file_contains "watchdog off prints saved" "$ROOT/out" "WATCHDOG_ENABLED=0 saved"
assert_eq "watchdog off preserves comments" \
    "$(count_in_file "$SETTINGS" "# leading comment")" "1"
assert_file_contains "watchdog off preserves EGRESS_REGION" "$SETTINGS" 'EGRESS_REGION="DE"'
assert_file_contains "watchdog off preserves OTHER_VAR" "$SETTINGS" "OTHER_VAR=keepme"
assert_file_contains "watchdog off preserves EVIL line" "$SETTINGS" "EVIL=\$(touch"
assert_eq "watchdog off writes one WATCHDOG_ENABLED line" \
    "$(count_in_file "$SETTINGS" "WATCHDOG_ENABLED=")" "1"
assert_eq "watchdog off sets WATCHDOG_ENABLED=0" \
    "$(count_in_file "$SETTINGS" "WATCHDOG_ENABLED=0")" "1"
assert_file_mode "settings.conf mode 600 after watchdog off" "$SETTINGS" "-rw-------"
assert_file_absent "watchdog off does not source settings" "$ROOT/evil_marker"
assert_eq "watchdog off made no core calls" "0" "$(core_calls)"
assert_eq "watchdog off made no curl calls" "0" "$(count_calls 'call seq=')"

# Missing settings file: off creates it atomically with mode 600.
rm -f "$SETTINGS"
run_cli watchdog off
assert_rc "watchdog off with missing settings exits 0" 0 "$WD_RC"
assert_file_contains "watchdog off creates settings with disabled line" \
    "$SETTINGS" "WATCHDOG_ENABLED=0"
assert_file_mode "created settings mode 600" "$SETTINGS" "-rw-------"

finish_tests
