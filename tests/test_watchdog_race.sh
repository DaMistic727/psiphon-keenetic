#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: generation guard race (manual rotate during core check) for a
# would-be-OK liveness check and a would-be-denied trace verdict.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

wait_and_replace_client() {
    _warc_gen=$1
    if wait_for_file "$MOCK_CURL_DIR/delay.marker" 150; then
        replace_mock_client "$_warc_gen"
        return 0
    fi
    return 1
}

# ---------------------------------------------------------------------------
# Race A: generation changes while liveness curl is in flight (would be OK)
# ---------------------------------------------------------------------------
printf '\n--- generation race during liveness (result would be OK) ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=3 generation=1 \
    rotation_performed=0 rotation_suppressed=0 \
    last_rotation_at=55 last_wan_ok=1000000004 updated=1000000005
old_client=$(cat "$RUN_DIR/client.pid")
curl_conf_set trace_ip=198.51.100.99
curl_conf_set trace_loc=US
curl_conf_set delay_url_match=generate_204
curl_conf_set delay_proxied=1
curl_conf_set delay_sec=1
"$WATCHDOG_BIN" > "$ROOT/out" 2> "$ROOT/err" &
wd_pid=$!
track_pid "$wd_pid"
if wait_and_replace_client 2; then
    wait "$wd_pid"
    WD_RC=$?
    assert_rc "race during liveness exits 4" 4 "$WD_RC"
    assert_eq "state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
    assert_eq "last_result generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_result)"
    assert_eq "last_reason generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_reason)"
    assert_eq "slow_fail_count unchanged" "3" "$(kv_get "$STATE_FILE" slow_fail_count)"
    assert_eq "last_success unchanged" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
    assert_eq "exit IP unchanged" "203.0.113.1" "$(kv_get "$STATE_FILE" last_exit_ip)"
    assert_eq "country unchanged" "DE" "$(kv_get "$STATE_FILE" last_country)"
    assert_eq "google country unchanged" "CH" \
        "$(kv_get "$STATE_FILE" last_google_country)"
    assert_eq "google check unchanged" "1000000002" \
        "$(kv_get "$STATE_FILE" last_google_check)"
    assert_eq "evaluated generation unchanged" "1" "$(kv_get "$STATE_FILE" generation)"
    assert_eq "last_wan_ok unchanged" "1000000004" "$(kv_get "$STATE_FILE" last_wan_ok)"
    assert_eq "rotation_performed 0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
    assert_eq "rotation_suppressed 0" "0" "$(kv_get "$STATE_FILE" rotation_suppressed)"
    assert_eq "last_rotation_at preserved" "55" "$(kv_get "$STATE_FILE" last_rotation_at)"
    assert_file_absent "no rotate.request on discarded result" "$RUN_DIR/rotate.request"
    assert_eq "no watchdog-initiated rotation" "0" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
    assert_eq "no rotation-done event" "0" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"
    assert_eq "generation file reflects manual rotation" "2" \
        "$(cat "$RUN_DIR/generation")"
    new_client=$(cat "$RUN_DIR/client.pid")
    assert_ne "client changed by manual rotation" "$old_client" "$new_client"
    if test_pid_alive "$new_client"; then
        pass "replacement client alive"
    else
        fail "replacement client alive"
    fi
    assert_file_contains "stdout summary shows STARTING" "$ROOT/out" "state=STARTING"
else
    kill -TERM "$wd_pid" 2>/dev/null || true
    wait_pid_gone "$wd_pid" 30 || true
    fail "race A: liveness delay marker did not appear"
fi

# ---------------------------------------------------------------------------
# Race B: generation changes while trace curl is in flight (would be denied)
# ---------------------------------------------------------------------------
printf '\n--- generation race during trace (result would be denied-country) ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=2 generation=1 \
    rotation_performed=0 rotation_suppressed=0 \
    last_rotation_at=55 last_wan_ok=1000000004 updated=1000000005
old_client=$(cat "$RUN_DIR/client.pid")
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
curl_conf_set delay_url_match=cdn-cgi/trace
curl_conf_set delay_proxied=1
curl_conf_set delay_sec=1
"$WATCHDOG_BIN" > "$ROOT/out" 2> "$ROOT/err" &
wd_pid=$!
track_pid "$wd_pid"
if wait_and_replace_client 2; then
    wait "$wd_pid"
    WD_RC=$?
    assert_rc "race during trace exits 4" 4 "$WD_RC"
    assert_eq "state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
    assert_eq "last_result generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_result)"
    assert_eq "last_reason generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_reason)"
    assert_eq "slow_fail_count unchanged" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
    assert_eq "last_success unchanged" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
    assert_eq "discarded denied exit IP not committed" "203.0.113.1" \
        "$(kv_get "$STATE_FILE" last_exit_ip)"
    assert_eq "discarded denied country not committed" "DE" \
        "$(kv_get "$STATE_FILE" last_country)"
    assert_eq "google country unchanged" "CH" \
        "$(kv_get "$STATE_FILE" last_google_country)"
    assert_eq "google check unchanged" "1000000002" \
        "$(kv_get "$STATE_FILE" last_google_check)"
    assert_eq "evaluated generation unchanged" "1" "$(kv_get "$STATE_FILE" generation)"
    assert_eq "last_wan_ok unchanged" "1000000004" "$(kv_get "$STATE_FILE" last_wan_ok)"
    assert_eq "rotation_performed 0 on discarded deny" "0" \
        "$(kv_get "$STATE_FILE" rotation_performed)"
    assert_eq "rotation_suppressed 0 on discarded deny" "0" \
        "$(kv_get "$STATE_FILE" rotation_suppressed)"
    assert_eq "last_rotation_at preserved" "55" "$(kv_get "$STATE_FILE" last_rotation_at)"
    assert_file_absent "no rotate.request for discarded deny" "$RUN_DIR/rotate.request"
    assert_eq "no USR1 for discarded deny" "0" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
    assert_eq "no rotation-done for discarded deny" "0" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"
    assert_eq "generation file reflects manual rotation" "2" \
        "$(cat "$RUN_DIR/generation")"
    new_client=$(cat "$RUN_DIR/client.pid")
    assert_ne "client changed by manual rotation" "$old_client" "$new_client"
    if test_pid_alive "$new_client"; then
        pass "replacement client alive"
    else
        fail "replacement client alive"
    fi
else
    kill -TERM "$wd_pid" 2>/dev/null || true
    wait_pid_gone "$wd_pid" 30 || true
    fail "race B: trace delay marker did not appear"
fi

finish_tests
