#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.3 P1.2): independent backup check prevents rotation for a
# single unavailable liveness resource; error classes (wan/dns/tls/socks5/
# endpoint) in watchdog.state; wall clock rollback/future timestamps do not
# leave watchdog or watchdogd stuck in grace/backoff.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

setup_daemon_conf() {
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
}

printf '\n--- primary liveness failure + backup trace success: no rotation ---\n'
setup_watchdog_case
curl_conf_set live_rc=7
curl_conf_set live_code=000
curl_conf_set trace_rc=0
curl_conf_set trace_ip=198.51.100.44
curl_conf_set trace_loc=NL
run_watchdog --no-rotate
assert_rc "backup check health exits 0" 0 "$WD_RC"
assert_eq "backup check state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "backup check updated exit IP" "198.51.100.44" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "backup check updated country" "NL" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "backup check no rotation requested" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
assert_eq "backup check primary liveness tried twice" "2" \
    "$(count_calls 'url=https://www.gstatic.com/generate_204')"
assert_eq "backup check trace fetched once" "1" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"
assert_file_contains "backup check logged" "$LOG_DIR/watchdog.log" \
    "backup trace check succeeded"
assert_eq "backup check clears error class" "none" \
    "$(kv_get "$STATE_FILE" last_error_class)"

printf '\n--- error classes: endpoint, socks5, tls, dns, wan ---\n'
setup_watchdog_case
curl_conf_set live_rc=0
curl_conf_set live_code=503
curl_conf_set trace_rc=7
run_watchdog --no-rotate
assert_rc "endpoint liveness failure exits 1" 1 "$WD_RC"
assert_eq "endpoint class" "endpoint" "$(kv_get "$STATE_FILE" last_error_class)"
assert_eq "endpoint result tunnel-dead" "tunnel-dead" \
    "$(kv_get "$STATE_FILE" last_result)"

setup_watchdog_case
curl_conf_set live_rc=7
curl_conf_set live_code=000
curl_conf_set trace_rc=7
run_watchdog --no-rotate
assert_rc "socks5 liveness failure exits 1" 1 "$WD_RC"
assert_eq "socks5 class" "socks5" "$(kv_get "$STATE_FILE" last_error_class)"

setup_watchdog_case
curl_conf_set live_rc=60
curl_conf_set live_code=000
run_watchdog --no-rotate
assert_rc "proxied TLS failure exits 3" 3 "$WD_RC"
assert_eq "proxied TLS class" "tls" "$(kv_get "$STATE_FILE" last_error_class)"
assert_eq "proxied TLS state LOCAL_ERROR" "LOCAL_ERROR" \
    "$(kv_get "$STATE_FILE" state)"

setup_watchdog_case
curl_conf_set wan_cf_rc=6
curl_conf_set wan_gh_rc=6
curl_conf_set wan_cf_code=000
curl_conf_set wan_gh_code=000
run_watchdog
assert_rc "direct DNS failure exits 2" 2 "$WD_RC"
assert_eq "direct DNS state UPSTREAM_DOWN" "UPSTREAM_DOWN" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "direct DNS class" "dns" "$(kv_get "$STATE_FILE" last_error_class)"

setup_watchdog_case
curl_conf_set wan_cf_code=503
curl_conf_set wan_gh_code=502
run_watchdog
assert_rc "direct HTTP endpoint failure exits 2" 2 "$WD_RC"
assert_eq "direct endpoint class" "endpoint" \
    "$(kv_get "$STATE_FILE" last_error_class)"

setup_watchdog_case
curl_conf_set wan_cf_rc=7
curl_conf_set wan_gh_rc=28
curl_conf_set wan_cf_code=000
curl_conf_set wan_gh_code=000
run_watchdog
assert_rc "direct WAN timeout exits 2" 2 "$WD_RC"
assert_eq "direct WAN class" "wan" "$(kv_get "$STATE_FILE" last_error_class)"

setup_watchdog_case
curl_conf_set wan_cf_rc=60
curl_conf_set wan_gh_rc=60
run_watchdog
assert_rc "direct TLS failure exits 3" 3 "$WD_RC"
assert_eq "direct TLS state LOCAL_ERROR" "LOCAL_ERROR" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "direct TLS class" "tls" "$(kv_get "$STATE_FILE" last_error_class)"

printf '\n--- future supervisor timestamp does not stick watchdog in grace ---\n'
setup_watchdog_case
settings_set STARTUP_GRACE_SEC 60
_future_now=$(date +%s)
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=0
started=$_future_now
client_started=$_future_now
updated=$((_future_now + 3600))
EOF
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check="$_future_now" last_success="$_future_now" \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=0 generation=1 rotation_performed=0 \
    rotation_suppressed=0 last_rotation_at=0 last_wan_ok="$_future_now" \
    updated="$_future_now"
run_watchdog --no-rotate
assert_rc "future supervisor timestamp does not cause grace exit 4" 0 "$WD_RC"
assert_eq "future timestamp check still evaluates tunnel" "OK" \
    "$(kv_get "$STATE_FILE" state)"

printf '\n--- watchdogd handles wall clock rollback and far-future backoff ---\n'
reset_runtime
install_mock_core
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
settings_set WATCHDOG_MODE daemon
settings_set CHECK_INTERVAL_SEC 7
settings_set RETRY_INTERVAL_SEC 3
settings_set STARTUP_GRACE_SEC 1
setup_daemon_conf
_now=$(date +%s)
seed_daemon_state \
    backoff_stage=2 backoff_until=$((_now + 7200)) hour_start=0 \
    hour_rotations=5 next_run=$((_now + 7200)) last_delay_sec=0 \
    last_core_exit=0 last_rotation_performed=0 updated=$((_now + 3600))
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
WD_RC=$?
assert_rc "watchdogd --once after clock rollback exits 0" 0 "$WD_RC"
assert_eq "clock rollback resets backoff stage" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "clock rollback clears backoff_until" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "clock rollback clears hour_rotations" "0" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "clock rollback uses normal check interval" "7" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_file_contains "clock rollback logged" "$ROOT/out" \
    "wall clock change detected"

_now=$(date +%s)
seed_daemon_state \
    backoff_stage=4 backoff_until=$((_now + 999999)) hour_start=$((_now - _now % 3600)) \
    hour_rotations=2 next_run=$((_now + 999999)) last_delay_sec=0 \
    last_core_exit=0 last_rotation_performed=0 updated="$_now"
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_rc "watchdogd --once with far-future backoff exits 0" 0 "$WD_RC"
assert_eq "far-future backoff cleared" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "far-future backoff stage reset" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "far-future backoff uses normal interval" "7" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"

finish_tests
