#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P0.1 Watchdog reliability):
# - Distinction between speed.cloudflare.com endpoint unavailability,
#   tunnel failure during speed test, and confirmed low throughput.
# - Parsing of NoticeConnectedServerRegion and NoticeTunnels bound to
#   active generation and client start time, rejecting stale/disconnected
#   or future notices across client.log / client.log.1 and fast restarts.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

iso_utc_at() {
    python3 -c 'import datetime, sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z"))' "$1"
}

json_value() {
    python3 -c '
import json, sys
d = json.load(sys.stdin)
cur = d
for key in sys.argv[1].split("."):
    cur = cur[int(key)] if isinstance(cur, list) else cur.get(key)
if cur is True:
    print("true")
elif cur is False:
    print("false")
elif cur is None:
    print("null")
else:
    print(cur)
' "$1" < "$ROOT/out"
}

json_validate() {
    python3 -c 'import json, sys; json.load(open(sys.argv[1]))' "$1" >/dev/null 2>&1
}

# ---------------------------------------------------------------------------
# 1. Speed endpoint HTTP 503/429 does NOT cause slow-tunnel or false rotation
# ---------------------------------------------------------------------------
printf '\n--- speed endpoint HTTP 503 does not increment slow_fail_count or rotate ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=0
curl_conf_set speed_http=503
curl_conf_set speed_size=0
curl_conf_set speed_start=0.1
curl_conf_set speed_total=0.2
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=1 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog
assert_rc "HTTP 503 from speed endpoint stays OK (exit 0)" 0 "$WD_RC"
assert_eq "state remains OK on speed endpoint 503" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "slow_fail_count preserved (not incremented, not reset)" "1" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "no rotation on speed endpoint 503" "0" \
    "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "no USR1 on speed endpoint 503" "0" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1")"
assert_file_contains "speed endpoint unavailability logged" "$LOG_DIR/watchdog.log" \
    "speed test unavailable"

printf '\n--- speed endpoint HTTP 200 with zero bytes is endpoint-unavailable ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 1
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=0
curl_conf_set speed_start=0.1
curl_conf_set speed_total=0.2
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=0 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog
assert_rc "HTTP 200 empty body stays OK (exit 0)" 0 "$WD_RC"
assert_eq "slow_fail_count stays 0 on empty speed body" "0" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "no rotation on empty speed body" "0" \
    "$(kv_get "$STATE_FILE" rotation_performed)"

# ---------------------------------------------------------------------------
# 2. Speed endpoint timeout/connect error while tunnel liveness STILL succeeds
# ---------------------------------------------------------------------------
printf '\n--- speed endpoint timeout (rc=28, 0 bytes) with live tunnel -> unavailable, no rotate ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=28
curl_conf_set live_after_speed_rc=0
curl_conf_set live_after_speed_code=204
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=1 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog
assert_rc "speed timeout with healthy tunnel exits 0" 0 "$WD_RC"
assert_eq "state OK when speed endpoint unreachable but tunnel live" "OK" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "slow_fail_count frozen on speed timeout with live tunnel" "1" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "no rotation when only speed endpoint timed out" "0" \
    "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "post-speed liveness re-check ran" "2" \
    "$(count_calls 'url=https://www.gstatic.com/generate_204')"
assert_file_contains "logged as endpoint unavailable" "$LOG_DIR/watchdog.log" \
    "speed test unavailable"

# ---------------------------------------------------------------------------
# 3. Tunnel dies during speed test (speed rc=7 AND post-speed liveness fails)
# ---------------------------------------------------------------------------
printf '\n--- speed curl rc=7 + post-speed liveness fails -> tunnel-dead (not slow-tunnel) ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 3
curl_conf_set speed_rc=7
curl_conf_set live_after_speed_rc=7
curl_conf_set live_after_speed_code=000
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=0 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog --no-rotate
assert_rc "tunnel death during speed test fails immediately (exit 1)" 1 "$WD_RC"
assert_eq "state BACKOFF on tunnel death during speed test" "BACKOFF" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "result is tunnel-dead (distinct from slow-tunnel)" "tunnel-dead" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "reason identifies speed failure" "speed-curl-rc-7" \
    "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "error class is socks5" "socks5" \
    "$(kv_get "$STATE_FILE" last_error_class)"
assert_eq "slow_fail_count untouched by tunnel-dead" "0" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"

# ---------------------------------------------------------------------------
# 4. Partial slow download (rc=28, HTTP 200, >= 50000 bytes, live tunnel) -> confirmed slow
# ---------------------------------------------------------------------------
printf '\n--- partial timeout with HTTP 200 and >= 50KB downloaded -> confirmed slow ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 2
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 2
curl_conf_set speed_rc=28
curl_conf_set speed_http=200
curl_conf_set speed_size=100000
curl_conf_set speed_start=0.1
curl_conf_set speed_total=25.1
curl_conf_set speed_emit_on_err=1
curl_conf_set live_after_speed_rc=0
curl_conf_set live_after_speed_code=204
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE \
    slow_fail_count=1 generation=1 last_rotation_at=0 \
    last_wan_ok=1000000004 updated=1000000005
run_watchdog --no-rotate
assert_rc "confirmed partial slow download hits FAIL_THRESHOLD (exit 1)" 1 "$WD_RC"
assert_eq "result is slow-tunnel for partial slow download" "slow-tunnel" \
    "$(kv_get "$STATE_FILE" last_result)"
assert_eq "slow_fail_count incremented to 2" "2" \
    "$(kv_get "$STATE_FILE" slow_fail_count)"

# ---------------------------------------------------------------------------
# 5. NoticeConnectedServerRegion and NoticeTunnels parsing + freshness/generation
# ---------------------------------------------------------------------------
printf '\n--- fresh ConnectedServerRegion and Tunnels notices parsed into watchdog & status ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts_old=$(iso_utc_at $((_started - 30)))
_ts_cur1=$(iso_utc_at $((_started + 5)))
_ts_cur2=$(iso_utc_at $((_started + 6)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log.1" <<EOF
{"data":{"serverRegion":"FR"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts_old"}
{"data":{"count":3},"noticeType":"Tunnels","timestamp":"$_ts_old"}
EOF
cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"serverRegion":"DE"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts_cur1"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts_cur2"}
EOF
run_watchdog --no-rotate
assert_rc "watchdog ok with fresh notices" 0 "$WD_RC"
assert_eq "watchdog persisted fresh server_region DE" "DE" \
    "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "watchdog persisted fresh tunnels_count 1" "1" \
    "$(kv_get "$STATE_FILE" last_tunnels_count)"

run_cli status --json
assert_rc "status --json exits 0" 0 "$WD_RC"
if json_validate "$ROOT/out"; then pass "status --json valid"; else fail "status --json valid"; fi
assert_eq "json tunnel.server_region is DE" "DE" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "json client.active_tunnels is 1" "1" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

run_cli status --kv
assert_rc "status --kv exits 0" 0 "$WD_RC"
assert_file_contains "kv emits tunnel.server_region=DE" "$ROOT/out" "tunnel.server_region=DE"
assert_file_contains "kv emits client.active_tunnels=1" "$ROOT/out" "client.active_tunnels=1"

printf '\n--- stale notices (before client_started - 2) are rejected ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts_stale=$(iso_utc_at $((_started - 20)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
{"data":{"serverRegion":"GB"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts_stale"}
{"data":{"count":2},"noticeType":"Tunnels","timestamp":"$_ts_stale"}
EOF
run_watchdog --no-rotate
assert_rc "watchdog ok with stale notices" 0 "$WD_RC"
assert_eq "stale server_region not stored" "" \
    "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "stale tunnels_count not stored" "" \
    "$(kv_get "$STATE_FILE" last_tunnels_count)"
run_cli status --json
assert_eq "stale json tunnel.server_region is null" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "stale json client.active_tunnels is null" "null" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

printf '\n--- same-second restart marker invalidates prior generation notices ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts_same=$(iso_utc_at "$_started")
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=2
restarts=1
last_exit=0
backoff=5
started=$((_started - 50))
client_started=$_started
updated=$_started
EOF
printf '2\n' > "$RUN_DIR/generation"
cat > "$LOG_DIR/client.log" <<EOF
{"data":{"serverRegion":"JP"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts_same"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts_same"}
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
EOF
run_watchdog --no-rotate
assert_rc "watchdog ok after fast restart" 0 "$WD_RC"
assert_eq "notices before last psiphon-run marker ignored (server_region)" "" \
    "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "notices before last psiphon-run marker ignored (tunnels)" "" \
    "$(kv_get "$STATE_FILE" last_tunnels_count)"
run_cli status --json
assert_eq "fast restart json server_region null" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "fast restart json active_tunnels null" "null" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

printf '\n--- Tunnels count=0 after ConnectedServerRegion clears active server_region ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts1=$(iso_utc_at $((_started + 5)))
_ts2=$(iso_utc_at $((_started + 20)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"serverRegion":"NL"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts1"}
{"data":{"count":0},"noticeType":"Tunnels","timestamp":"$_ts2"}
EOF
run_cli status --json
assert_eq "disconnected active_tunnels is 0" "0" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"
assert_eq "disconnected server_region is null" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"

printf '\n--- future-timestamped notice is rejected ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts_future=$(iso_utc_at $((_now + 3600)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
{"data":{"serverRegion":"CA"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts_future"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts_future"}
EOF
run_cli status --json
assert_eq "future notice server_region null" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "future notice active_tunnels null" "null" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

printf '\n--- auto-reconnect: Tunnels=0 followed by Tunnels=1 without new ConnectedServerRegion ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts1=$(iso_utc_at $((_started + 5)))
_ts2=$(iso_utc_at $((_started + 20)))
_ts3=$(iso_utc_at $((_started + 30)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"serverRegion":"DE"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts1"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts1"}
{"data":{"count":0},"noticeType":"Tunnels","timestamp":"$_ts2"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts3"}
EOF
run_watchdog --no-rotate
assert_rc "watchdog ok after in-process reconnect" 0 "$WD_RC"
assert_eq "watchdog clears pre-disconnect server_region across reconnect" "" \
    "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "watchdog records active tunnels=1 after reconnect" "1" \
    "$(kv_get "$STATE_FILE" last_tunnels_count)"
run_cli status --json
assert_eq "json clears pre-disconnect server_region across reconnect" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "json active_tunnels=1 after reconnect" "1" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

printf '\n--- tunnel-dead failure commits Tunnels=0 and clears stale server_region in watchdog.state ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts1=$(iso_utc_at $((_started + 5)))
_ts2=$(iso_utc_at $((_started + 50)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"serverRegion":"DE"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts1"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts1"}
EOF
run_watchdog --no-rotate
assert_rc "initial healthy watchdog run ok" 0 "$WD_RC"
assert_eq "initial last_server_region=DE" "DE" "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "initial last_tunnels_count=1" "1" "$(kv_get "$STATE_FILE" last_tunnels_count)"
# Tunnel drops: client logs Tunnels=0, liveness and trace both fail
printf '{"data":{"count":0},"noticeType":"Tunnels","timestamp":"%s"}\n' "$_ts2" >> "$LOG_DIR/client.log"
curl_conf_set live_rc=7
curl_conf_set live_code=000
curl_conf_set trace_rc=7
run_watchdog --no-rotate
assert_rc "tunnel-dead watchdog exits 1" 1 "$WD_RC"
assert_eq "tunnel-dead clears last_server_region in watchdog.state" "" \
    "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "tunnel-dead updates last_tunnels_count=0 in watchdog.state" "0" \
    "$(kv_get "$STATE_FILE" last_tunnels_count)"

printf '\n--- log rotation & watchdog.state fallback (OK vs BACKOFF) ---\n'
setup_watchdog_case
_now=$(date +%s)
_started=$((_now - 200))
_ts1=$(iso_utc_at $((_started + 5)))
_ts2=$(iso_utc_at $((_started + 40)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
# Case A: ConnectedServerRegion in rotated client.log.1, newer Tunnels in client.log
cat > "$LOG_DIR/client.log.1" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"serverRegion":"SG"},"noticeType":"ConnectedServerRegion","timestamp":"$_ts1"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"$_ts1"}
EOF
cat > "$LOG_DIR/client.log" <<EOF
{"data":{"count":2},"noticeType":"Tunnels","timestamp":"$_ts2"}
EOF
run_watchdog --no-rotate
assert_rc "watchdog across rotated log ok" 0 "$WD_RC"
assert_eq "rotated log preserves server_region SG" "SG" "$(kv_get "$STATE_FILE" last_server_region)"
assert_eq "rotated log reads latest tunnels=2" "2" "$(kv_get "$STATE_FILE" last_tunnels_count)"
# Case B: both client.log.1 and client.log rotate out all notices; OK state falls back cleanly
: > "$LOG_DIR/client.log.1"
: > "$LOG_DIR/client.log"
run_cli status --json
assert_eq "fresh OK watchdog.state fallback server_region=SG" "SG" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "fresh OK watchdog.state fallback active_tunnels=2" "2" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"
# Case C: watchdog.state is BACKOFF (same generation) -> MUST NOT fall back to old server_region/tunnels
kv_set "$STATE_FILE" state BACKOFF
run_cli status --json
assert_eq "BACKOFF watchdog.state does not leak server_region fallback" "null" \
    "$(json_value tunnel.server_region 2>/dev/null || true)"
assert_eq "BACKOFF watchdog.state does not leak active_tunnels fallback" "null" \
    "$(json_value client.active_tunnels 2>/dev/null || true)"

finish_tests
