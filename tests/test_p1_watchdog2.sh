#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage (P1-3 Watchdog 2.0 Core):
# - lib/notices.sh unified parsing of ConnectedServerRegion, Tunnels, AvailableEgressRegions
# - Service-aware check integration & per-generation interval caching (youtube, gemini, aistudio, custom)
# - Post-rotation validation with bounded MAX_IMMEDIATE_ROTATIONS & PSIPHON_ROTATION_BUDGET
# - WAN drop mid-rotation chain -> immediate UPSTREAM_DOWN
# - TURBO_MODE=1 (1st confirmed slow rotates; speed endpoint error still does not rotate)
# - MIN_THROUGHPUT_KBPS=0 disables throughput threshold check
# - Adaptive intervals in psiphon-watchdogd (UPSTREAM_DOWN step-up, STABLE_CHECK_INTERVAL_SEC, rotation_count)

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/cli.out" 2> "$ROOT/cli.err"
    CLI_RC=$?
    return 0
}

# ---------------------------------------------------------------------------
# 1. Unified lib/notices.sh exists and parses notices accurately
# ---------------------------------------------------------------------------
printf '\n--- lib/notices.sh unified parser ---\n'
assert_file_exists "lib/notices.sh exists" "$REPO_DIR/lib/notices.sh"

if [ -r "$REPO_DIR/lib/notices.sh" ]; then
    setup_watchdog_case
    _now=$(date +%s)
    _iso_now=$(date -u +%Y-%m-%dT%H:%M:%S)
    cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting 2026-01-01T00:00:00Z
{"data":{"serverRegion":"NL"},"noticeType":"ConnectedServerRegion","timestamp":"${_iso_now}.000Z"}
{"data":{"count":1},"noticeType":"Tunnels","timestamp":"${_iso_now}.100Z"}
{"data":{"regions":["DE","NL","FR"]},"noticeType":"AvailableEgressRegions","timestamp":"${_iso_now}.200Z"}
EOF
    # shellcheck disable=SC2016  # single-quoted script is evaluated by child sh
    _nout=$("$TEST_SHELL_BIN" -c '
        . "$1"
        notices_parse_connection_logs "$2" "$3" "$4" || exit 1
        printf "sr=%s tn=%s\n" "$NOTICE_SERVER_REGION" "$NOTICE_ACTIVE_TUNNELS"
        notices_parse_available_regions "$2" "$3" "$4" || exit 2
        printf "regs=%s\n" "$NOTICE_REGIONS_LIST"
    ' _ "$REPO_DIR/lib/notices.sh" "$((_now - 60))" "$((_now + 300))" "$LOG_DIR/client.log" 2>&1)
    assert_contains "notices.sh parses serverRegion=NL" "$_nout" "sr=NL"
    assert_contains "notices.sh parses active tunnels=1" "$_nout" "tn=1"
    assert_contains "notices.sh parses AvailableEgressRegions" "$_nout" "regs=DE NL FR"
fi

# ---------------------------------------------------------------------------
# 2. Service check integration & per-generation interval caching
# ---------------------------------------------------------------------------
printf '\n--- service check integration: gemini refused + caching ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE gemini
settings_set YOUTUBE_CHECK_INTERVAL_SEC 1800
settings_set GEMINI_CHECK_INTERVAL_SEC 1800
curl_conf_set trace_loc=NL
curl_conf_set google_gl=NL
curl_conf_set 'gem_stream_body=["wrb.fr",null,"BardErrorInfo",[1060,null]]'
run_watchdog --no-rotate
assert_rc "gemini refused triggers BACKOFF (--no-rotate)" 1 "$WD_RC"
assert_eq "state BACKOFF on gemini refused" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result gemini-refused" "gemini-refused" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_youtube_verdict ok" "ok" "$(kv_get "$STATE_FILE" last_youtube_verdict)"
assert_eq "last_gemini_verdict gemini-refused" "gemini-refused" "$(kv_get "$STATE_FILE" last_gemini_verdict)"

printf '\n--- service check per-generation interval caching ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE ai
settings_set YOUTUBE_CHECK_INTERVAL_SEC 3600
settings_set GEMINI_CHECK_INTERVAL_SEC 3600
settings_set AISTUDIO_CHECK_INTERVAL_SEC 3600
curl_conf_set trace_loc=NL
curl_conf_set google_gl=NL
curl_conf_set 'gem_stream_body=["wrb.fr",null,"SWML_DESCRIPTION Berlin"]'
curl_conf_set aistudio_http=200
run_watchdog --no-rotate
assert_rc "ai profile healthy exits 0" 0 "$WD_RC"
assert_eq "last_youtube_verdict ok" "ok" "$(kv_get "$STATE_FILE" last_youtube_verdict)"
assert_eq "last_gemini_verdict ok" "ok" "$(kv_get "$STATE_FILE" last_gemini_verdict)"
assert_eq "last_aistudio_verdict ok" "ok" "$(kv_get "$STATE_FILE" last_aistudio_verdict)"
assert_num_ge "youtube called on first check" "$(count_calls 'youtube.com')" 1
assert_num_ge "gemini called on first check" "$(count_calls 'gemini.google.com')" 1
assert_num_ge "aistudio called on first check" "$(count_calls 'aistudio.google.com')" 1

# Second check in same generation within interval: cached (zero service calls).
rm -f "$MOCK_CURL_DIR/calls.log"
run_watchdog --no-rotate
assert_rc "cached second check exits 0" 0 "$WD_RC"
assert_eq "youtube cached (0 calls)" "0" "$(count_calls 'youtube.com')"
assert_eq "gemini cached (0 calls)" "0" "$(count_calls 'gemini.google.com')"
assert_eq "aistudio cached (0 calls)" "0" "$(count_calls 'aistudio.google.com')"

# External 503 on AI Studio -> inconclusive -> must NOT rotate or fail!
printf '\n--- service check inconclusive (503) never rotates ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE aistudio
settings_set YOUTUBE_CHECK_INTERVAL_SEC 0
settings_set AISTUDIO_CHECK_INTERVAL_SEC 0
curl_conf_set trace_loc=NL
curl_conf_set google_gl=NL
curl_conf_set aistudio_http=503
run_watchdog
assert_rc "aistudio 503 inconclusive stays OK" 0 "$WD_RC"
assert_eq "state OK on inconclusive aistudio" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_aistudio_verdict inconclusive" "inconclusive" "$(kv_get "$STATE_FILE" last_aistudio_verdict)"
assert_eq "no rotation on inconclusive service" "0" "$(kv_get "$STATE_FILE" rotation_performed)"

# Custom check with CUSTOM_CHECK_ROTATE=1 triggers failure.
printf '\n--- custom check integration ---\n'
setup_watchdog_case
settings_set CHECK_CUSTOM 1
settings_set CUSTOM_CHECK_URL "https://custom.example.test/health"
settings_set CUSTOM_CHECK_EXPECT_CODE 200
settings_set CUSTOM_CHECK_EXPECT_SUBSTR "healthy"
settings_set CUSTOM_CHECK_ROTATE 1
curl_conf_set custom_http=200
curl_conf_set custom_body="degraded"
run_watchdog --no-rotate
assert_rc "custom check mismatch with rotate=1 exits 1" 1 "$WD_RC"
assert_eq "last_result custom-failed" "custom-failed" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_custom_verdict custom-failed" "custom-failed" "$(kv_get "$STATE_FILE" last_custom_verdict)"

# ---------------------------------------------------------------------------
# 3. Post-rotation validation & bounded MAX_IMMEDIATE_ROTATIONS
# ---------------------------------------------------------------------------
printf '\n--- post-rotation validation: 1st bad (RU) -> 2nd immediate rotation OK ---\n'
setup_watchdog_case
settings_set MAX_IMMEDIATE_ROTATIONS 2
settings_set MAX_ROTATIONS_PER_HOUR 6
# Initial gen 1: denied RU
curl_conf_set trace_loc=RU
curl_conf_set trace_ip=198.51.100.40
# Install staged per-generation curl configs:
# After 1st rotation (gen 2): still denied IR; after 2nd rotation (gen 3): allowed NL.
cat > "$MOCK_SUP_DIR/after_rotate.conf" <<'EOF'
trace_loc=IR
trace_ip=198.51.100.41
EOF
# Wait: mock-supervisor copies after_rotate.conf on every rotation; let's use
# REGION_POOL=DE NL FR so gen 2 can fail via youtube country-mismatch or let's
# make mock-curl vary by generation! We can test both: first let's verify
# MAX_IMMEDIATE_ROTATIONS=2 caps at 2 rotations when every new gen is denied.
run_watchdog
assert_rc "2 consecutive bad rotations stop at MAX_IMMEDIATE_ROTATIONS=2" 1 "$WD_RC"
assert_eq "state BACKOFF after 2 bad rotations" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_count=2" "2" "$(kv_get "$STATE_FILE" rotation_count)"
assert_eq "generation advanced by 2 to gen 3" "3" "$(cat "$RUN_DIR/generation")"
assert_eq "exactly 2 USR1 requests sent" "2" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"

printf '\n--- PSIPHON_ROTATION_BUDGET caps immediate rotations ---\n'
setup_watchdog_case
settings_set MAX_IMMEDIATE_ROTATIONS 4
settings_set MAX_ROTATIONS_PER_HOUR 6
curl_conf_set trace_loc=RU
after_rotate_from_current trace_loc=IR trace_ip=198.51.100.42
PSIPHON_ROTATION_BUDGET=1 run_watchdog
unset PSIPHON_ROTATION_BUDGET
assert_rc "budget=1 caps rotations at 1" 1 "$WD_RC"
assert_eq "rotation_count capped at 1 by budget" "1" "$(kv_get "$STATE_FILE" rotation_count)"
assert_eq "generation is 2 under budget=1" "2" "$(cat "$RUN_DIR/generation")"
assert_eq "only 1 USR1 sent under budget=1" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"

printf '\n--- post-rotation immediate recovery: 1st bad -> 2nd OK ---\n'
setup_watchdog_case
settings_set MAX_IMMEDIATE_ROTATIONS 2
settings_set WATCHDOG_PROFILE gemini
settings_set YOUTUBE_CHECK_INTERVAL_SEC 3600
settings_set GEMINI_CHECK_INTERVAL_SEC 3600
curl_conf_set trace_loc=NL
curl_conf_set google_gl=NL
curl_conf_set 'gem_stream_body=["wrb.fr",null,"BardErrorInfo",[1060,null]]'
# Write a tiny wrapper around mock-curl that serves refused on gen 2 and ok on gen 3.
_orig_curl="$ROOT/mockcurl/curl"
mv "$_orig_curl" "$ROOT/mockcurl/curl.real"
cat > "$_orig_curl" <<EOF
#!/bin/sh
_g=\$(cat "$RUN_DIR/generation" 2>/dev/null || echo 1)
if [ "\$_g" = "3" ]; then
    printf 'gem_stream_body=["wrb.fr",null,"SWML_DESCRIPTION Berlin"]\ntrace_loc=DE\ngoogle_gl=DE\ntrace_ip=198.51.100.99\n' >> "$MOCK_CURL_DIR/conf"
fi
exec "$ROOT/mockcurl/curl.real" "\$@"
EOF
chmod 755 "$_orig_curl"
run_watchdog
assert_rc "2nd immediate rotation passes gemini validation -> OK" 0 "$WD_RC"
assert_eq "state OK after 2nd immediate rotation" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "rotation_performed=1" "1" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_count=2" "2" "$(kv_get "$STATE_FILE" rotation_count)"
assert_eq "generation is 3" "3" "$(kv_get "$STATE_FILE" generation)"
assert_eq "final country DE" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "final gemini verdict ok" "ok" "$(kv_get "$STATE_FILE" last_gemini_verdict)"

printf '\n--- WAN drop mid-rotation chain aborts with UPSTREAM_DOWN ---\n'
setup_watchdog_case
settings_set MAX_IMMEDIATE_ROTATIONS 3
settings_set TUNNEL_READY_TIMEOUT_SEC 1
settings_set POST_ROTATE_POLL_SEC 1
curl_conf_set trace_loc=RU
# After 1st rotation, both tunnel and WAN fail -> must stop immediately as UPSTREAM_DOWN!
after_rotate_from_current wan_cf_rc=28 wan_gh_rc=28 live_rc=28 trace_rc=28
run_watchdog
assert_rc "WAN drop mid-rotation exits 2 (UPSTREAM_DOWN)" 2 "$WD_RC"
assert_eq "state UPSTREAM_DOWN on WAN drop during rotation" "UPSTREAM_DOWN" \
    "$(kv_get "$STATE_FILE" state)"
assert_eq "stopped after 1 rotation (no 2nd rotation on WAN loss)" "1" \
    "$(count_in_file "$MOCK_SUP_DIR/events.log" "USR1 request=1")"

# ---------------------------------------------------------------------------
# 4. TURBO_MODE=1 & MIN_THROUGHPUT_KBPS=0
# ---------------------------------------------------------------------------
printf '\n--- TURBO_MODE=1 rotates on 1st confirmed slow measurement ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set FAIL_THRESHOLD 3
settings_set TURBO_MODE 1
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=5.1
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE slow_fail_count=0 generation=1
run_watchdog --no-rotate
assert_rc "TURBO_MODE=1 triggers failure on 1st slow sample" 1 "$WD_RC"
assert_eq "state BACKOFF on 1st slow in TURBO_MODE" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result slow-tunnel" "slow-tunnel" "$(kv_get "$STATE_FILE" last_result)"

printf '\n--- TURBO_MODE=1 still does NOT rotate on speed endpoint outage ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 800
settings_set TURBO_MODE 1
curl_conf_set speed_rc=0
curl_conf_set speed_http=503
curl_conf_set speed_size=0
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.1 last_country=DE slow_fail_count=0 generation=1
run_watchdog
assert_rc "TURBO_MODE=1 endpoint 503 stays OK" 0 "$WD_RC"
assert_eq "no rotation on endpoint 503 under TURBO_MODE" "0" "$(kv_get "$STATE_FILE" rotation_performed)"

printf '\n--- MIN_THROUGHPUT_KBPS=0 disables speed threshold check ---\n'
setup_watchdog_case
settings_set BULK_TEST_MB 1
settings_set MIN_THROUGHPUT_KBPS 0
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.1
curl_conf_set speed_total=20.1
run_watchdog --no-rotate
assert_rc "MIN_THROUGHPUT_KBPS=0 skips speed test and exits 0" 0 "$WD_RC"
assert_eq "speed.cloudflare.com not fetched when MIN_THROUGHPUT_KBPS=0" "0" \
    "$(count_calls 'speed.cloudflare.com')"

# ---------------------------------------------------------------------------
# 5. CLI config validation for P1-3 keys
# ---------------------------------------------------------------------------
printf '\n--- config set validation for P1-3 keys ---\n'
setup_watchdog_case
run_cli config set TURBO_MODE 1
assert_ne "TURBO_MODE=1 rejected when BULK_TEST_MB=0" "0" "$CLI_RC"
run_cli config set BULK_TEST_MB 1
assert_rc "BULK_TEST_MB=1 accepted" 0 "$CLI_RC"
run_cli config set TURBO_MODE 1
assert_rc "TURBO_MODE=1 accepted when BULK_TEST_MB>=1" 0 "$CLI_RC"
run_cli config set MAX_IMMEDIATE_ROTATIONS 2
assert_rc "MAX_IMMEDIATE_ROTATIONS=2 accepted" 0 "$CLI_RC"
run_cli config set MAX_IMMEDIATE_ROTATIONS 9
assert_ne "MAX_IMMEDIATE_ROTATIONS=9 rejected" "0" "$CLI_RC"
run_cli config set STABLE_CHECK_INTERVAL_SEC 900
assert_rc "STABLE_CHECK_INTERVAL_SEC=900 accepted" 0 "$CLI_RC"
run_cli config set MIN_THROUGHPUT_KBPS 0
assert_rc "MIN_THROUGHPUT_KBPS=0 accepted" 0 "$CLI_RC"

# ---------------------------------------------------------------------------
# 6. psiphon-watchdogd adaptive intervals & rotation_count accounting
# ---------------------------------------------------------------------------
printf '\n--- watchdogd adaptive UPSTREAM_DOWN step-up & reset ---\n'
reset_runtime
install_mock_core
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
settings_set WATCHDOG_MODE daemon
settings_set CHECK_INTERVAL_SEC 300
settings_set RETRY_INTERVAL_SEC 60
settings_set STABLE_CHECK_INTERVAL_SEC 900
settings_set MAX_ROTATIONS_PER_HOUR 6
mkdir -p "$MOCK_CORE_DIR"
cat > "$MOCK_CORE_DIR/conf" <<'EOF'
core_exit=2
core_state=UPSTREAM_DOWN
core_result=upstream-down
core_reason=wan-probe-failed
core_rot_performed=0
core_rot_suppressed=0
EOF
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_eq "1st UPSTREAM_DOWN delay = RETRY (60)" "60" "$(kv_get "$DAEMON_STATE" last_delay_sec)"
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_eq "2nd UPSTREAM_DOWN delay = 2*RETRY (120)" "120" "$(kv_get "$DAEMON_STATE" last_delay_sec)"
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_eq "3rd UPSTREAM_DOWN delay = CHECK (300)" "300" "$(kv_get "$DAEMON_STATE" last_delay_sec)"

# Recovery to OK resets upstream_streak and starts ok_streak toward STABLE_CHECK_INTERVAL_SEC.
cat > "$MOCK_CORE_DIR/conf" <<'EOF'
core_exit=0
core_state=OK
core_result=ok
core_reason=ok
core_rot_performed=0
core_rot_suppressed=0
EOF
_i=1
while [ "$_i" -le 5 ]; do
    "$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
    _i=$((_i + 1))
done
assert_eq "5 consecutive OK still uses CHECK_INTERVAL_SEC (300)" "300" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_eq "6th consecutive OK in same gen scales to STABLE_CHECK_INTERVAL_SEC (900)" "900" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"

# Generation change resets ok_streak back to CHECK_INTERVAL_SEC immediately.
# Make mock core write generation=2 & rotation_count=2 on OK-after-rotation.
cat > "$PREFIX/sbin/psiphon-watchdog" <<EOF
#!/bin/sh
cat > "$STATE_FILE" <<'ST'
state=OK
last_result=ok
last_reason=ok
generation=2
rotation_performed=1
rotation_count=2
rotation_suppressed=0
ST
exit 0
EOF
chmod 755 "$PREFIX/sbin/psiphon-watchdog"
"$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
assert_eq "generation change resets delay back to CHECK_INTERVAL_SEC (300)" "300" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_eq "hour_rotations incremented by rotation_count=2" "2" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"

finish_tests
