#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: rotation request delivery, post-rotation recheck, denied country,
# --no-rotate suppression, single rotation per invocation, post-rotation race.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

write_client_denied_state() {
    seed_core_state \
        state=OK last_result=ok last_reason=ok \
        last_check=1000000001 last_success=1000000000 \
        last_exit_ip=203.0.113.1 last_country=DE \
        last_google_country=CH last_google_check=1000000002 \
        slow_fail_count=0 generation=1 \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=0 last_wan_ok=1000000004 updated=1000000005
}

# ---------------------------------------------------------------------------
# 1. Tunnel failure (liveness fails both attempts) -> rotate -> pass -> OK
# ---------------------------------------------------------------------------
printf '\n--- tunnel failure rotates and new generation passes ---\n'
setup_watchdog_case
write_client_denied_state
old_client=$(cat "$RUN_DIR/client.pid")
curl_conf_set live_rc=7
curl_conf_set live_code=000
curl_conf_set trace_rc=7
after_rotate_from_current live_rc=0 live_code=204 trace_rc=0 \
    trace_ip=198.51.100.20 trace_loc=NL
run_watchdog
assert_rc "rotation followed by healthy tunnel exits 0" 0 "$WD_RC"
assert_eq "state OK after rotation" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result ok" "ok" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason ok" "ok" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=0" "0" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "generation updated to 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "new exit IP recorded" "198.51.100.20" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "new country recorded" "NL" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count reset after rotation" "0" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_num_ge "last_success updated" "$(kv_get "$STATE_FILE" last_success)" "1000000006"
assert_num_ge "last_rotation_at set" "$(kv_get "$STATE_FILE" last_rotation_at)" "1000000006"
assert_num_ge "last_wan_ok set" "$(kv_get "$STATE_FILE" last_wan_ok)" "1000000006"
assert_eq "rotate request delivered exactly once" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "no USR1 without request file" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=0")"
assert_eq "exactly one rotation/restart in invocation" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done gen=2")"
assert_file_absent "rotate.request file removed" "$RUN_DIR/rotate.request"
assert_eq "generation file is 2" "2" "$(cat "$RUN_DIR/generation")"
new_client=$(cat "$RUN_DIR/client.pid")
assert_ne "client PID changed after rotation" "$old_client" "$new_client"
if test_pid_alive "$new_client"; then
    pass "new client process is alive"
else
    fail "new client process is alive (PID $new_client)"
fi
assert_eq "two failing liveness attempts plus one ready poll" "3" \
    "$(count_calls 'url=https://www.gstatic.com/generate_204')"
assert_eq "proxied trace fetched once for failed backup and once after rotation" "2" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"
assert_eq "WAN probes not repeated after rotation" "2" \
    "$(count_calls 'socks=0 noproxy=1 url=')"
assert_file_contains "stdout summary reports OK" "$ROOT/out" "state=OK"
assert_file_contains "watchdog log records rotation request" \
    "$LOG_DIR/watchdog.log" "rotation requested"

# ---------------------------------------------------------------------------
# 2. Denied country -> rotate -> new allowed country -> OK
# ---------------------------------------------------------------------------
printf '\n--- denied country rotates and new country is accepted ---\n'
setup_watchdog_case
write_client_denied_state
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current trace_loc=DE trace_ip=198.51.100.30
run_watchdog
assert_rc "denied-country rotation followed by allowed country exits 0" 0 "$WD_RC"
assert_eq "state OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "rotation_performed=1 for denied-country rotation" "1" \
    "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "final exit IP from new generation" "198.51.100.30" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "final country DE" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "denied rotation requested once" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "denied rotation done once" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done gen=2")"
assert_eq "two proxied trace checks (old denied + new allowed)" "2" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"
assert_file_absent "rotate.request consumed" "$RUN_DIR/rotate.request"
assert_eq "generation file 2" "2" "$(cat "$RUN_DIR/generation")"

# ---------------------------------------------------------------------------
# 3a. Post-rotation recheck still denied -> BACKOFF exit 1, one rotation only
# ---------------------------------------------------------------------------
printf '\n--- post-rotation recheck still denied -> BACKOFF, no second rotation ---\n'
setup_watchdog_case
write_client_denied_state
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current trace_loc=RU trace_ip=198.51.100.41
run_watchdog
assert_rc "still-denied after rotation exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result denied-country" "denied-country" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason denied-RU" "denied-RU" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=1 survives BACKOFF" "1" \
    "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "exit IP from new generation" "198.51.100.41" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country RU" "RU" "$(kv_get "$STATE_FILE" last_country)"
assert_num_ge "last_rotation_at survives" "$(kv_get "$STATE_FILE" last_rotation_at)" "1000000006"
assert_eq "last_success not updated on BACKOFF" "1000000000" \
    "$(kv_get "$STATE_FILE" last_success)"
assert_eq "exactly one rotation request" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "total rotation-done events is one" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"
assert_eq "rotation-done is gen 2" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done gen=2")"
assert_eq "generation file remains 2 (no second rotation)" "2" \
    "$(cat "$RUN_DIR/generation")"
assert_file_absent "no rotate.request pending" "$RUN_DIR/rotate.request"
assert_eq "two proxied trace checks" "2" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"

# ---------------------------------------------------------------------------
# 3b. Post-rotation tunnel never becomes ready -> BACKOFF new-tunnel-not-ready
# ---------------------------------------------------------------------------
printf '\n--- post-rotation liveness never ready -> BACKOFF timeout ---\n'
setup_watchdog_case
write_client_denied_state
settings_set TUNNEL_READY_TIMEOUT_SEC 1
settings_set POST_ROTATE_POLL_SEC 1
curl_conf_set live_rc=7
curl_conf_set live_code=000
curl_conf_set trace_rc=7
after_rotate_from_current live_rc=7 live_code=000 trace_rc=7
run_watchdog
assert_rc "post-rotation readiness timeout exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF on readiness timeout" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result new-tunnel-not-ready" "new-tunnel-not-ready" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_performed=1 on readiness timeout" "1" \
    "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "only one rotation request" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "only one rotation-done" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"
assert_eq "generation file stays 2" "2" "$(cat "$RUN_DIR/generation")"

# ---------------------------------------------------------------------------
# 3c. Post-rotation trace failure -> BACKOFF (post mode is not inconclusive)
# ---------------------------------------------------------------------------
printf '\n--- post-rotation trace network failure -> BACKOFF ---\n'
setup_watchdog_case
write_client_denied_state
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current trace_rc=7 trace_loc=US trace_ip=198.51.100.60
run_watchdog
assert_rc "post-rotation trace failure exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF on post-rotation trace failure" "BACKOFF" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result trace-failed" "trace-failed" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "generation 2" "2" "$(kv_get "$STATE_FILE" generation)"
assert_eq "only one rotation request" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
assert_eq "only one rotation-done" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"

# ---------------------------------------------------------------------------
# 4. --no-rotate on denied country: BACKOFF, suppressed, no request, contract fields
# ---------------------------------------------------------------------------
printf '\n--- --no-rotate suppression on denied country ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=2 generation=1 \
    rotation_performed=0 rotation_suppressed=0 \
    last_rotation_at=77 last_wan_ok=1000000004 updated=1000000005
old_client=$(cat "$RUN_DIR/client.pid")
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
run_watchdog --no-rotate
assert_rc "--no-rotate denial exits 1" 1 "$WD_RC"
assert_eq "state BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result denied-country" "denied-country" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason denied-RU" "denied-RU" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "rotation_performed=0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed=1" "1" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_eq "generation remains evaluated generation 1" "1" "$(kv_get "$STATE_FILE" generation)"
assert_eq "parsed trace candidate IP stored" "198.51.100.40" \
    "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "parsed trace candidate country stored" "RU" \
    "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count preserved" "2" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success preserved" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_rotation_at preserved" "77" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_eq "last_google_country preserved" "CH" \
    "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "last_google_check preserved" "1000000002" \
    "$(kv_get "$STATE_FILE" last_google_check)"
assert_num_ge "last_wan_ok updated on failure after WAN pass" \
    "$(kv_get "$STATE_FILE" last_wan_ok)" "1000000006"
assert_eq "no USR1 sent under --no-rotate" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
assert_eq "no generation change under --no-rotate" "1" \
    "$(cat "$RUN_DIR/generation")"
assert_eq "client PID unchanged under --no-rotate" "$old_client" \
    "$(cat "$RUN_DIR/client.pid")"
assert_file_absent "no rotate.request under --no-rotate" "$RUN_DIR/rotate.request"
assert_file_contains "stdout summary shows suppression" "$ROOT/out" "rotation_suppressed=1"

# ---------------------------------------------------------------------------
# 5. Generation changes again after rotation while polling ready -> STARTING exit 4
# ---------------------------------------------------------------------------
printf '\n--- generation changes again during post-rotation ready poll ---\n'
setup_watchdog_case
write_client_denied_state
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
after_rotate_from_current trace_loc=US trace_ip=198.51.100.70 \
    live_rc=7 live_code=000 \
    delay_url_match=generate_204 delay_proxied=1 delay_sec=1
"$WATCHDOG_BIN" > "$ROOT/out" 2> "$ROOT/err" &
wd_pid=$!
track_pid "$wd_pid"
if wait_for_file "$MOCK_CURL_DIR/delay.marker" 150; then
    replace_mock_client 3
    wait "$wd_pid"
    WD_RC=$?
    assert_rc "second generation change exits 4" 4 "$WD_RC"
    assert_eq "state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
    assert_eq "last_result generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_result)"
    assert_eq "last_reason generation-changed" "generation-changed" \
        "$(kv_get "$STATE_FILE" last_reason)"
    assert_eq "rotation_performed=1 survives second generation change" "1" \
        "$(kv_get "$STATE_FILE" rotation_performed)"
    assert_num_ge "last_rotation_at survives" \
        "$(kv_get "$STATE_FILE" last_rotation_at)" "1000000006"
    assert_eq "only one rotation request" "1" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"
    assert_eq "only one rotation-done" "1" \
        "$(count_in_file "$MOCK_SUP_DIR/events.log" "rotation-done")"
    assert_eq "generation file is 3" "3" "$(cat "$RUN_DIR/generation")"
else
    kill -TERM "$wd_pid" 2>/dev/null || true
    wait_pid_gone "$wd_pid" 30 || true
    fail "second generation change race: delay marker did not appear"
fi

finish_tests
