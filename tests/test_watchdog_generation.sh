#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: generation boundaries for trace/Google candidates, Google throttle
# on a known denied verdict, and slow_fail_count reset after a manual rotate.
# These guard against carrying old-generation candidate data into a post-rotation
# result or into a new generation.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

seed_generation_baseline() {
    seed_core_state \
        state=OK last_result=ok last_reason=ok \
        last_check=1000000001 last_success=1000000000 \
        last_exit_ip=203.0.113.1 last_country=DE \
        last_google_country=CH last_google_check=1000000002 \
        slow_fail_count=0 generation=1 \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=55 last_wan_ok=1000000004 updated=1000000005
}

# ---------------------------------------------------------------------------
# 1. Post-rotation trace failure must not commit the pre-rotation candidate.
# ---------------------------------------------------------------------------
printf '\n--- post-rotation trace failure does not reuse old exit candidate ---\n'
setup_watchdog_case
seed_generation_baseline
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current trace_rc=7 trace_loc=US trace_ip=198.51.100.60
run_watchdog
assert_rc "post-rotation trace failure exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "result trace-failed" "trace-failed" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "old denied exit IP was not committed" "203.0.113.1" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "old denied country was not committed" "DE" \
    "$(kv_get "$STATE_FILE" last_country)"
assert_eq "only one rotation request" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"

# ---------------------------------------------------------------------------
# 2. Readiness timeout must not commit the pre-rotation trace candidate.
# ---------------------------------------------------------------------------
printf '\n--- readiness timeout does not reuse old exit candidate ---\n'
setup_watchdog_case
seed_generation_baseline
settings_set TUNNEL_READY_TIMEOUT_SEC 1
settings_set POST_ROTATE_POLL_SEC 1
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current live_rc=7 live_code=000 trace_loc=US trace_ip=198.51.100.60
run_watchdog
assert_rc "readiness timeout exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "result new-tunnel-not-ready" "new-tunnel-not-ready" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "old denied exit IP was not committed on timeout" "203.0.113.1" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "old denied country was not committed on timeout" "DE" \
    "$(kv_get "$STATE_FILE" last_country)"
assert_eq "only one rotation request on timeout" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"

# ---------------------------------------------------------------------------
# 3. google profile: denied exit rotates, then the new generation is checked
#    by YouTube again in the same invocation (not skipped by the old throttle).
# ---------------------------------------------------------------------------
printf '\n--- post-rotation google check runs and records new verdict ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
settings_set GOOGLE_CHECK_INTERVAL_SEC 3600
seed_generation_baseline
curl_conf_set trace_loc=US
curl_conf_set trace_ip=198.51.100.50
curl_conf_set google_gl=RU
after_rotate_from_current trace_loc=US trace_ip=198.51.100.60 google_gl=DE
run_watchdog
assert_rc "google denial rotates and new DE exit passes" 0 "$WD_RC"
assert_eq "state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "new exit IP recorded" "198.51.100.60" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "new google verdict recorded" "DE" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "YouTube was checked once per generation" "2" \
    "$(count_calls 'url=https://www.youtube.com/')"
assert_eq "one rotation-done event" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done gen=2")"

# ---------------------------------------------------------------------------
# 4. A post-rotation google denial is final for this invocation, and a
#    throttled next check must not treat the known denied verdict as OK.
# ---------------------------------------------------------------------------
printf '\n--- post-rotation google denial and throttled denied verdict ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
settings_set GOOGLE_CHECK_INTERVAL_SEC 3600
seed_generation_baseline
curl_conf_set live_fail_times=2
curl_conf_set live_fail_rc=7
curl_conf_set live_fail_code=000
curl_conf_set trace_rc=7
curl_conf_set trace_loc=US
curl_conf_set trace_ip=198.51.100.50
after_rotate_from_current live_fail_times=0 live_rc=0 live_code=204 \
    trace_rc=0 trace_loc=US trace_ip=198.51.100.60 google_gl=RU
run_watchdog
assert_rc "post-rotation google denial exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF after google denial" "BACKOFF" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "result google-denied" "google-denied" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "google country RU stored" "RU" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "one YouTube call in first invocation" "1" \
    "$(count_calls 'url=https://www.youtube.com/')"
google_calls_before=$(count_calls 'url=https://www.youtube.com/')

run_watchdog --no-rotate
assert_rc "throttled known google-denied verdict still fails" 1 "$WD_RC"
assert_eq "state BACKOFF on throttled denied" "BACKOFF" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "result google-denied on throttled denied" "google-denied" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_suppressed=1" "1" \
    "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "last_google_country remains RU" "RU" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "no new YouTube call while throttled" "$google_calls_before" \
    "$(count_calls 'url=https://www.youtube.com/')"

# ---------------------------------------------------------------------------
# 5. Manual rotate (generation changed outside watchdog) resets slow_fail_count;
#    the first slow sample on the new generation must not trigger rotation.
# ---------------------------------------------------------------------------
printf '\n--- manual rotate resets slow failure count on new generation ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
seed_generation_baseline
# slow speed (~102 KB/s after first byte)
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=10.1
replace_mock_client 2
run_watchdog --no-rotate
assert_rc "first slow check on new generation stays OK" 0 "$WD_RC"
assert_eq "state OK after first slow check on new generation" "OK" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "slow_fail_count is 1, not 2" "1" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "generation 2 committed" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "no rotation requested" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
assert_eq "new exit IP recorded" "198.51.100.10" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"

# ---------------------------------------------------------------------------
# 6. WAN outage still freezes counters even when the generation changed
#    outside watchdog (the reset belongs to evaluation, not to frozen paths).
# ---------------------------------------------------------------------------
printf '\n--- upstream down freezes counters across manual generation change ---\n'
setup_watchdog_case
seed_generation_baseline
seed_core_state slow_fail_count=3 generation=1 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    last_success=1000000000 last_wan_ok=1000000004 \
    last_rotation_at=55
curl_conf_set wan_cf_rc=7
curl_conf_set wan_cf_code=000
curl_conf_set wan_gh_rc=7
curl_conf_set wan_gh_code=000
replace_mock_client 2
run_watchdog --no-rotate
assert_rc "upstream down with new generation exits 2" 2 "$WD_RC"
assert_eq "state UPSTREAM_DOWN" "UPSTREAM_DOWN" "$(kv_get "$STATE_FILE" state)"
assert_eq "slow_fail_count frozen" "3" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "generation frozen" "1" "$(kv_get "$STATE_FILE" generation)"
assert_eq "exit IP frozen" "203.0.113.1" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country frozen" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "google country frozen" "CH" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "google check frozen" "1000000002" \
    "$(kv_get "$STATE_FILE" last_google_check)"
assert_eq "last_success frozen" "1000000000" \
    "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_wan_ok frozen" "1000000004" \
    "$(kv_get "$STATE_FILE" last_wan_ok)"
assert_eq "no rotation on upstream down" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"

# ---------------------------------------------------------------------------
# 7. google profile after manual rotate: recent last_google_check from the old
#    generation must not throttle the first YouTube check of the new one.
# ---------------------------------------------------------------------------
printf '\n--- manual rotate clears old google throttle verdict ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE google
settings_set GOOGLE_CHECK_INTERVAL_SEC 3600
_now=$(date +%s)
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=RU last_google_check="$_now" \
    slow_fail_count=0 generation=1 \
    rotation_performed=0 rotation_suppressed=0 \
    last_rotation_at=55 last_wan_ok=1000000004 updated=1000000005
replace_mock_client 2
curl_conf_set trace_loc=US
curl_conf_set trace_ip=198.51.100.70
curl_conf_set google_gl=DE
run_watchdog --no-rotate
assert_rc "google check of new generation passes" 0 "$WD_RC"
assert_eq "state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "new google verdict DE recorded" "DE" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "YouTube called once for new generation" "1" \
    "$(count_calls 'url=https://www.youtube.com/')"

finish_tests
