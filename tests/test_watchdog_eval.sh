#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: listener states, liveness semantics, trace failures/unparsable,
# optional google profile (denied/non-fatal/throttle), optional speed test.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

seed_frozen_baseline() {
    seed_core_state \
        state=OK last_result=ok last_reason=ok \
        last_check=1000000001 last_success=1000000000 \
        last_exit_ip=203.0.113.1 last_country=DE \
        last_google_country=CH last_google_check=1000000002 \
        slow_fail_count=3 generation=1 \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=77 last_wan_ok=1000000004 updated=1000000005
}

check_frozen_baseline() {
    _cfb_label=$1
    assert_eq "$_cfb_label: slow_fail_count frozen" "3" \
        "$(kv_get "$STATE_FILE" slow_fail_count)"
    assert_eq "$_cfb_label: last_success frozen" "1000000000" \
        "$(kv_get "$STATE_FILE" last_success)"
    assert_eq "$_cfb_label: last_exit_ip frozen" "203.0.113.1" \
        "$(kv_get "$STATE_FILE" last_exit_ip)"
    assert_eq "$_cfb_label: last_country frozen" "DE" \
        "$(kv_get "$STATE_FILE" last_country)"
    assert_eq "$_cfb_label: last_google_country frozen" "CH" \
        "$(kv_get "$STATE_FILE" last_google_country)"
    assert_eq "$_cfb_label: last_google_check frozen" "1000000002" \
        "$(kv_get "$STATE_FILE" last_google_check)"
    assert_eq "$_cfb_label: generation frozen" "1" \
        "$(kv_get "$STATE_FILE" generation)"
    assert_eq "$_cfb_label: last_wan_ok frozen" "1000000004" \
        "$(kv_get "$STATE_FILE" last_wan_ok)"
    assert_eq "$_cfb_label: rotation_performed 0" "0" \
        "$(kv_get "$STATE_FILE" rotation_performed)"
    assert_eq "$_cfb_label: rotation_suppressed 0" "0" \
        "$(kv_get "$STATE_FILE" rotation_suppressed)"
}

# ---------------------------------------------------------------------------
# Listener states
# ---------------------------------------------------------------------------
printf '\n--- listener wildcard -> LOCAL_ERROR ---\n'
setup_watchdog_case
seed_frozen_baseline
seed_net_tcp wildcard
run_watchdog
assert_rc "wildcard listener exits 3" 3 "$WD_RC"
assert_eq "state LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "result listener-not-loopback" "listener-not-loopback" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "reason listener-not-loopback" "listener-not-loopback" \
    "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "wildcard"
assert_eq "only WAN probes ran for wildcard listener" "2" "$(count_calls 'call seq=')"
assert_eq "no liveness for wildcard listener" "0" "$(count_calls 'generate_204')"
assert_file_absent "no rotate.request for wildcard listener" "$RUN_DIR/rotate.request"
assert_eq "no USR1 for wildcard listener" "0" "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

printf '\n--- listener on non-loopback address -> LOCAL_ERROR ---\n'
setup_watchdog_case
seed_frozen_baseline
seed_net_tcp other
run_watchdog
assert_rc "other-address listener exits 3" 3 "$WD_RC"
assert_eq "state LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "result listener-not-loopback" "listener-not-loopback" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "reason listener-not-loopback" "listener-not-loopback" \
    "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "other-listener"
assert_eq "no liveness for other listener" "0" "$(count_calls 'generate_204')"
assert_eq "no USR1 for other listener" "0" "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

printf '\n--- listener unavailable (NET_TCP_FILE unreadable) -> unknown, continue ---\n'
setup_watchdog_case
seed_net_tcp unknown
curl_conf_set trace_ip=198.51.100.11
curl_conf_set trace_loc=US
run_watchdog
assert_rc "unknown listener state continues to liveness and OK" 0 "$WD_RC"
assert_eq "state OK with unknown listener" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "exit IP updated" "198.51.100.11" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country updated" "US" "$(kv_get "$STATE_FILE" last_country)"
assert_file_contains "unknown listener logged" "$LOG_DIR/watchdog.log" \
    "listener state unknown"
assert_eq "liveness still ran for unknown listener" "1" \
    "$(count_calls 'url=https://www.gstatic.com/generate_204')"

printf '\n--- no listener -> failure no-listener (--no-rotate) ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=2 generation=1 \
    last_rotation_at=77 last_wan_ok=1000000004 updated=1000000005
seed_net_tcp no
run_watchdog --no-rotate
assert_rc "no-listener failure exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "result no-listener" "no-listener" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "reason no-listener" "no-listener" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=1" "1" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "exit IP preserved when no trace parsed" "203.0.113.1" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country preserved when no trace parsed" "DE" \
    "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count preserved" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success preserved" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_rotation_at preserved" "77" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_num_ge "last_wan_ok updated after WAN pass" \
    "$(kv_get "$STATE_FILE" last_wan_ok)" "1000000006"
assert_eq "no liveness probe for no-listener" "0" "$(count_calls 'generate_204')"
assert_eq "no USR1 for no-listener" "0" "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

# ---------------------------------------------------------------------------
# Liveness semantics
# ---------------------------------------------------------------------------
printf '\n--- liveness HTTP 200 (rc 0) without 204 is not healthy ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=2 generation=1 \
    last_rotation_at=77 last_wan_ok=1000000004 updated=1000000005
curl_conf_set live_code=200
curl_conf_set live_rc=0
curl_conf_set trace_rc=7
run_watchdog --no-rotate
assert_rc "liveness 200 without 204 and failed backup exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "result tunnel-dead" "tunnel-dead" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "reason http-200" "http-200" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=1" "1" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "exit IP preserved (no parsed trace)" "203.0.113.1" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country preserved (no parsed trace)" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count preserved" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success preserved" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_rotation_at preserved" "77" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_eq "liveness attempted twice" "2" "$(count_calls 'generate_204')"
assert_eq "independent backup trace attempted once" "1" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"

printf '\n--- liveness first attempt fails, second returns 204 ---\n'
setup_watchdog_case
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE slow_fail_count=2
curl_conf_set live_fail_times=1
curl_conf_set live_fail_rc=7
curl_conf_set live_rc=0
curl_conf_set live_code=204
curl_conf_set trace_ip=198.51.100.12
curl_conf_set trace_loc=US
run_watchdog --no-rotate
assert_rc "second liveness attempt succeeding exits 0" 0 "$WD_RC"
assert_eq "state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "liveness attempted twice for recovery" "2" "$(count_calls 'generate_204')"
assert_eq "exit IP from trace" "198.51.100.12" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country from trace" "US" "$(kv_get "$STATE_FILE" last_country)"

# ---------------------------------------------------------------------------
# Trace failures, unparsable trace, local-class trace error
# ---------------------------------------------------------------------------
printf '\n--- trace network failure -> STARTING inconclusive ---\n'
setup_watchdog_case
seed_frozen_baseline
curl_conf_set trace_rc=7
run_watchdog
assert_rc "trace network failure exits 4" 4 "$WD_RC"
assert_eq "state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result trace-failed" "trace-failed" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason curl-rc-7" "curl-rc-7" "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "trace-failed"
assert_file_absent "no rotate.request for inconclusive trace" "$RUN_DIR/rotate.request"
assert_eq "no USR1 for inconclusive trace" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
assert_eq "generation file untouched" "1" "$(cat "$RUN_DIR/generation")"

printf '\n--- trace unparsable (missing ip) -> STARTING inconclusive ---\n'
setup_watchdog_case
seed_frozen_baseline
curl_conf_set trace_rc=0
curl_conf_set trace_ip=
curl_conf_set trace_loc=US
run_watchdog
assert_rc "unparsable trace exits 4" 4 "$WD_RC"
assert_eq "state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result trace-unparsed" "trace-unparsed" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason missing-ip" "missing-ip" "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "trace-unparsed"
assert_file_absent "no rotate.request for unparsable trace" "$RUN_DIR/rotate.request"
assert_eq "no USR1 for unparsable trace" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

printf '\n--- trace local-class curl rc 60 -> LOCAL_ERROR ---\n'
setup_watchdog_case
seed_frozen_baseline
curl_conf_set trace_rc=60
run_watchdog
assert_rc "trace local rc 60 exits 3" 3 "$WD_RC"
assert_eq "state LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result local-error" "local-error" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason curl-rc-60" "curl-rc-60" "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "trace-local"
assert_eq "no USR1 for trace local error" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

# ---------------------------------------------------------------------------
# Optional google profile
# ---------------------------------------------------------------------------
printf '\n--- google profile denied with --no-rotate ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=0 \
    slow_fail_count=2 generation=1 \
    last_rotation_at=77 last_wan_ok=1000000004 updated=1000000005
now_before=$(date +%s)
curl_conf_set google_gl=RU
run_watchdog --no-rotate
assert_rc "google denied exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result google-denied" "google-denied" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason denied-RU" "denied-RU" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=1" "1" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "last_google_country updated to RU" "RU" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_num_ge "last_google_check updated" "$(kv_get "$STATE_FILE" last_google_check)" \
    "$now_before"
assert_eq "trace exit IP committed on failure" "198.51.100.10" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "trace country committed on failure" "US" \
    "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count preserved" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success preserved" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_rotation_at preserved" "77" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_eq "youtube fetched once" "1" "$(count_calls 'youtube.com')"
assert_eq "no USR1 on google-denied --no-rotate" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

printf '\n--- google profile network failure is non-fatal ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=DE last_google_check=0 slow_fail_count=0 generation=1
now_before=$(date +%s)
curl_conf_set google_rc=7
run_watchdog --no-rotate
assert_rc "google network failure still exits 0" 0 "$WD_RC"
assert_eq "state OK after non-fatal google failure" "OK" "$(kv_get "$STATE_FILE" state)"
assert_num_ge "last_google_check updated on non-fatal failure" \
    "$(kv_get "$STATE_FILE" last_google_check)" "$now_before"
assert_eq "last_google_country preserved on non-fatal failure" "DE" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_file_contains "non-fatal google failure logged" "$LOG_DIR/watchdog.log" \
    "google check non-fatal failure"
assert_eq "youtube fetched once" "1" "$(count_calls 'youtube.com')"

printf '\n--- google profile unparsable GL is non-fatal ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=DE last_google_check=0 slow_fail_count=0 generation=1
now_before=$(date +%s)
curl_conf_set google_rc=0
curl_conf_set google_gl=
run_watchdog --no-rotate
assert_rc "unparsable google GL still exits 0" 0 "$WD_RC"
assert_eq "state OK after unparsable GL" "OK" "$(kv_get "$STATE_FILE" state)"
assert_num_ge "last_google_check updated on unparsable GL" \
    "$(kv_get "$STATE_FILE" last_google_check)" "$now_before"
assert_eq "last_google_country preserved on unparsable GL" "DE" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_file_contains "unparsable GL logged" "$LOG_DIR/watchdog.log" \
    "google check non-fatal failure"
assert_eq "youtube fetched once for unparsable GL" "1" "$(count_calls 'youtube.com')"

printf '\n--- google profile throttle and interval behavior ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
settings_set GOOGLE_CHECK_INTERVAL_SEC 3600
now=$(date +%s)
recent=$((now - 100))
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=DE last_google_check="$recent" slow_fail_count=0 generation=1
curl_conf_set google_gl=RU
run_watchdog --no-rotate
assert_rc "throttled google check exits 0" 0 "$WD_RC"
assert_eq "state OK when youtube fetch throttled" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "youtube not fetched during throttle interval" "0" "$(count_calls 'youtube.com')"
assert_eq "last_google_check preserved while throttled" "$recent" \
    "$(kv_get "$STATE_FILE" last_google_check)"
assert_eq "last_google_country preserved while throttled" "DE" \
    "$(kv_get "$STATE_FILE" last_google_country)"
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CURL_DIR/live.count"
old_check=$((now - 4000))
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=DE last_google_check="$old_check" slow_fail_count=0 generation=1
curl_conf_reset
curl_conf_set google_gl=US
now_before=$(date +%s)
run_watchdog --no-rotate
assert_rc "google check after interval exits 0" 0 "$WD_RC"
assert_eq "youtube fetched after interval elapsed" "1" "$(count_calls 'youtube.com')"
assert_num_ge "last_google_check refreshed after interval" \
    "$(kv_get "$STATE_FILE" last_google_check)" "$now_before"
assert_eq "last_google_country updated to US" "US" \
    "$(kv_get "$STATE_FILE" last_google_country)"
# Interval 0 forces a check even when last_google_check is recent.
settings_set GOOGLE_CHECK_INTERVAL_SEC 0
rm -f "$MOCK_CURL_DIR/calls.log" "$MOCK_CURL_DIR/live.count"
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=DE last_google_check="$recent" slow_fail_count=0 generation=1
run_watchdog --no-rotate
assert_rc "google check with interval 0 exits 0" 0 "$WD_RC"
assert_eq "youtube fetched when interval is 0" "1" "$(count_calls 'youtube.com')"
assert_eq "last_google_country updated with interval 0" "US" \
    "$(kv_get "$STATE_FILE" last_google_country)"

printf '\n--- google profile local-class curl rc 60 -> LOCAL_ERROR ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
seed_frozen_baseline
curl_conf_set google_rc=60
run_watchdog
assert_rc "google local rc 60 exits 3" 3 "$WD_RC"
assert_eq "state LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result local-error" "local-error" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason curl-rc-60" "curl-rc-60" "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "google-local"
assert_eq "no USR1 on google local error" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

# ---------------------------------------------------------------------------
# Optional speed test
# ---------------------------------------------------------------------------
printf '\n--- speed test fast resets slow_fail_count ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=1.1
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE slow_fail_count=1 generation=1
run_watchdog --no-rotate
assert_rc "fast speed test exits 0" 0 "$WD_RC"
assert_eq "state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "fast speed test resets slow_fail_count to 0" "0" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_num_ge "last_success updated on fast test" \
    "$(kv_get "$STATE_FILE" last_success)" "1000000006"
assert_eq "exit IP updated" "198.51.100.10" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country updated" "US" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "speed test called once with configured size" "1" \
    "$(count_calls 'url=https://speed.cloudflare.com/__down?bytes=1048576')"
assert_file_contains "speed test uses SOCKS" "$MOCK_CURL_DIR/calls.log" \
    "socks=1 noproxy=0 url=https://speed.cloudflare.com/__down?bytes=1048576"

printf '\n--- speed test first slow stays OK with count=1 ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=2.1
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE slow_fail_count=0 generation=1
run_watchdog --no-rotate
assert_rc "first slow speed test remains OK (exit 0)" 0 "$WD_RC"
assert_eq "state OK below FAIL_THRESHOLD" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result ok" "ok" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "slow_fail_count incremented to 1" "1" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_num_ge "last_success updated on OK after first slow" \
    "$(kv_get "$STATE_FILE" last_success)" "1000000006"
assert_file_contains "slow speed test logged" "$LOG_DIR/watchdog.log" "speed test slow"

printf '\n--- speed test slow twice -> BACKOFF with --no-rotate ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=2.1
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=1 generation=1 last_rotation_at=77 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog --no-rotate
assert_rc "second consecutive slow test exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result slow-tunnel" "slow-tunnel" "$(kv_get "$STATE_FILE" last_result)"
assert_contains "slow reason mentions slow-" "$(kv_get "$STATE_FILE" last_reason)" "slow-"
assert_eq "slow_fail_count is 2" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "rotation_performed=0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=1" "1" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "last_success preserved" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "exit IP committed from trace" "198.51.100.10" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country committed from trace" "US" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "last_rotation_at preserved" "77" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_eq "no USR1 on suppressed slow failure" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

printf '\n--- speed test slow twice with rotation allowed -> rotate, fast -> OK ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=2.1
after_rotate_from_current speed_start=0.1 speed_total=1.1
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=1 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog
assert_rc "slow-tunnel rotation followed by fast test exits 0" 0 "$WD_RC"
assert_eq "state OK after speed rotation" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "slow_fail_count reset to 0 after rotation" "0" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "one rotation request" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "one rotation-done gen=2" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done gen=2")"
assert_eq "speed test ran before and after rotation" "2" \
    "$(count_calls 'url=https://speed.cloudflare.com/__down?bytes=1048576')"

printf '\n--- speed test local-class curl rc 60 -> LOCAL_ERROR ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
seed_frozen_baseline
curl_conf_set speed_rc=60
run_watchdog
assert_rc "speed local rc 60 exits 3" 3 "$WD_RC"
assert_eq "state LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result local-error" "local-error" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason curl-rc-60" "curl-rc-60" "$(kv_get "$STATE_FILE" last_reason)"
check_frozen_baseline "speed-local"
assert_eq "no USR1 on speed local error" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

finish_tests
