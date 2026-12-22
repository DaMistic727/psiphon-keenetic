#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: UPSTREAM_DOWN, LOCAL_ERROR, frozen counters, lock busy/stale,
# startup grace and missing supervisor/client branches.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

# ---------------------------------------------------------------------------
# 1. UPSTREAM_DOWN: both direct WAN probes fail network-class; counters frozen
# ---------------------------------------------------------------------------
printf '\n--- UPSTREAM_DOWN (network-class failures) ---\n'
setup_watchdog_case
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.77 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=4 generation=4 \
    rotation_performed=1 rotation_suppressed=0 \
    last_rotation_at=123 last_wan_ok=1000000004 updated=1000000005
curl_conf_set wan_cf_rc=7
curl_conf_set wan_gh_rc=28
export HTTP_PROXY=http://127.0.0.1:9
export HTTPS_PROXY=http://127.0.0.1:9
export ALL_PROXY=socks5://127.0.0.1:9
export http_proxy=http://127.0.0.1:9
export https_proxy=http://127.0.0.1:9
run_watchdog
unset HTTP_PROXY HTTPS_PROXY ALL_PROXY http_proxy https_proxy

assert_rc "UPSTREAM_DOWN exit code is 2" 2 "$WD_RC"
assert_eq "state is UPSTREAM_DOWN" "UPSTREAM_DOWN" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result is upstream-down" "upstream-down" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason reports network-class curl rc" "curl-rc-28" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "slow_fail_count frozen" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success frozen" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_exit_ip frozen" "203.0.113.77" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "last_country frozen" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "last_google_country frozen" "CH" "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "last_google_check frozen" "1000000002" "$(kv_get "$STATE_FILE" last_google_check)"
assert_eq "generation frozen" "4" "$(kv_get "$STATE_FILE" generation)"
assert_eq "last_wan_ok frozen" "1000000004" "$(kv_get "$STATE_FILE" last_wan_ok)"
assert_eq "last_rotation_at preserved" "123" "$(kv_get "$STATE_FILE" last_rotation_at)"
assert_eq "rotation_performed reset to 0 for this invocation" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed 0" "0" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_num_ge "last_check updated" "$(kv_get "$STATE_FILE" last_check)" "1000000006"
assert_num_ge "updated advanced" "$(kv_get "$STATE_FILE" updated)" "1000000006"

assert_file_absent "no rotate.request written" "$RUN_DIR/rotate.request"
assert_file_contains "summary printed to stdout" "$ROOT/out" "state=UPSTREAM_DOWN"
assert_file_contains "summary logged" "$LOG_DIR/watchdog.log" "state=UPSTREAM_DOWN"
if [ -r "$MOCK_SUP_DIR/events.log" ] && grep -F -e "USR1" "$MOCK_SUP_DIR/events.log" >/dev/null 2>&1; then
    fail "no USR1 sent to supervisor on UPSTREAM_DOWN"
else
    pass "no USR1 sent to supervisor on UPSTREAM_DOWN"
fi
assert_eq "generation file untouched" "1" "$(cat "$RUN_DIR/generation")"
assert_eq "only two WAN curl probes ran" "2" "$(count_calls 'call seq=')"
assert_eq "no liveness probe ran" "0" "$(count_calls 'generate_204')"
assert_file_contains "cloudflare WAN probe is direct with --noproxy" \
    "$MOCK_CURL_DIR/calls.log" "socks=0 noproxy=1 url=https://www.cloudflare.com/cdn-cgi/trace"
assert_file_contains "github WAN probe is direct with --noproxy" \
    "$MOCK_CURL_DIR/calls.log" "socks=0 noproxy=1 url=https://api.github.com/zen"
assert_file_not_contains "proxy environment was sanitized for curl" \
    "$MOCK_CURL_DIR/calls.log" "proxy_env=set"

printf '\n--- UPSTREAM_DOWN (HTTP non-2xx/3xx) ---\n'
curl_conf_reset
seed_core_state slow_fail_count=4 generation=4 last_success=1000000000
curl_conf_set wan_cf_code=503
curl_conf_set wan_gh_code=500
run_watchdog
assert_rc "HTTP 5xx WAN probes exit 2" 2 "$WD_RC"
assert_eq "state is UPSTREAM_DOWN for HTTP failures" "UPSTREAM_DOWN" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_reason is http-500" "http-500" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "no liveness probe after HTTP WAN failure" "0" "$(count_calls 'generate_204')"
assert_eq "counters still frozen" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"

# ---------------------------------------------------------------------------
# 2. LOCAL_ERROR: direct WAN local-class rc 60 and liveness TLS rc 60
# ---------------------------------------------------------------------------
printf '\n--- LOCAL_ERROR (direct WAN curl rc 60) ---\n'
setup_watchdog_case
seed_core_state \
    last_success=1000000000 last_exit_ip=203.0.113.77 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=4 generation=4 last_rotation_at=123 \
    last_wan_ok=1000000004 updated=1000000005
curl_conf_set wan_cf_rc=60
curl_conf_set wan_gh_rc=7
run_watchdog
assert_rc "LOCAL_ERROR exit code is 3" 3 "$WD_RC"
assert_eq "state is LOCAL_ERROR" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result is local-error" "local-error" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason is curl-rc-60" "curl-rc-60" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "slow_fail_count frozen on LOCAL_ERROR" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success frozen on LOCAL_ERROR" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_exit_ip frozen on LOCAL_ERROR" "203.0.113.77" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "last_country frozen on LOCAL_ERROR" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "last_google_country frozen on LOCAL_ERROR" "CH" "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "last_google_check frozen on LOCAL_ERROR" "1000000002" "$(kv_get "$STATE_FILE" last_google_check)"
assert_eq "generation frozen on LOCAL_ERROR" "4" "$(kv_get "$STATE_FILE" generation)"
assert_eq "last_wan_ok frozen on LOCAL_ERROR" "1000000004" "$(kv_get "$STATE_FILE" last_wan_ok)"
assert_eq "rotation_performed 0 on LOCAL_ERROR" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed 0 on LOCAL_ERROR" "0" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_file_absent "no rotate.request on WAN LOCAL_ERROR" "$RUN_DIR/rotate.request"
if [ -r "$MOCK_SUP_DIR/events.log" ] && grep -F -e "USR1" "$MOCK_SUP_DIR/events.log" >/dev/null 2>&1; then
    fail "no USR1 on WAN LOCAL_ERROR"
else
    pass "no USR1 on WAN LOCAL_ERROR"
fi
assert_eq "no tunnel liveness probe on WAN LOCAL_ERROR" "0" "$(count_calls 'generate_204')"

printf '\n--- LOCAL_ERROR (liveness TLS rc 60) ---\n'
setup_watchdog_case
seed_core_state \
    last_success=1000000000 last_exit_ip=203.0.113.77 last_country=DE \
    last_google_country=CH last_google_check=1000000002 \
    slow_fail_count=4 generation=4 last_rotation_at=123 \
    last_wan_ok=1000000004 updated=1000000005
curl_conf_reset
curl_conf_set live_rc=60
curl_conf_set live_code=000
run_watchdog
assert_rc "liveness rc 60 exits 3" 3 "$WD_RC"
assert_eq "state is LOCAL_ERROR for liveness TLS failure" "LOCAL_ERROR" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result is local-error" "local-error" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "last_reason is curl-rc-60" "curl-rc-60" "$(kv_get "$STATE_FILE" last_reason)"
assert_eq "slow_fail_count frozen on liveness LOCAL_ERROR" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "last_success frozen on liveness LOCAL_ERROR" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "last_exit_ip frozen on liveness LOCAL_ERROR" "203.0.113.77" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "last_country frozen on liveness LOCAL_ERROR" "DE" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "last_google_country frozen on liveness LOCAL_ERROR" "CH" "$(kv_get "$STATE_FILE" last_google_country)"
assert_eq "last_google_check frozen on liveness LOCAL_ERROR" "1000000002" "$(kv_get "$STATE_FILE" last_google_check)"
assert_eq "generation frozen on liveness LOCAL_ERROR" "4" "$(kv_get "$STATE_FILE" generation)"
assert_eq "last_wan_ok frozen on liveness LOCAL_ERROR" "1000000004" "$(kv_get "$STATE_FILE" last_wan_ok)"
assert_eq "rotation_performed 0" "0" "$(kv_get "$STATE_FILE" rotation_performed)"
assert_eq "rotation_suppressed 0" "0" "$(kv_get "$STATE_FILE" rotation_suppressed)"
assert_file_absent "no rotate.request on liveness LOCAL_ERROR" "$RUN_DIR/rotate.request"
if [ -r "$MOCK_SUP_DIR/events.log" ] && grep -F -e "USR1" "$MOCK_SUP_DIR/events.log" >/dev/null 2>&1; then
    fail "no USR1 on liveness LOCAL_ERROR"
else
    pass "no USR1 on liveness LOCAL_ERROR"
fi
assert_eq "liveness local rc aborts after one attempt" "1" "$(count_calls 'generate_204')"
assert_eq "no proxied trace after liveness LOCAL_ERROR" "0" \
    "$(count_calls 'socks=1 noproxy=0 url=https://www.cloudflare.com/cdn-cgi/trace')"
assert_file_contains "liveness probe uses SOCKS" "$MOCK_CURL_DIR/calls.log" \
    "socks=1 noproxy=0 url=https://www.gstatic.com/generate_204"

printf '\n--- WAN passes when one probe succeeds even if the other is local-class ---\n'
setup_watchdog_case
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.77 last_country=DE slow_fail_count=4 generation=1
curl_conf_reset
curl_conf_set wan_cf_code=204
curl_conf_set wan_cf_rc=0
curl_conf_set wan_gh_rc=60
run_watchdog
assert_rc "OK when one WAN probe succeeds" 0 "$WD_RC"
assert_eq "state is OK" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "exit IP updated from trace" "198.51.100.10" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "country updated from trace" "US" "$(kv_get "$STATE_FILE" last_country)"
assert_eq "slow_fail_count preserved on OK when speed test disabled" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"

# ---------------------------------------------------------------------------
# Check lock busy (exit 75, state untouched) and stale lock recovery
# ---------------------------------------------------------------------------
printf '\n--- check lock busy and stale lock ---\n'
setup_watchdog_case
seed_core_state state=OK last_result=ok last_reason=ok last_success=1000000000 \
    last_exit_ip=203.0.113.77 last_country=DE slow_fail_count=3 generation=4
cp "$STATE_FILE" "$ROOT/state.before"
install_script "$TESTS_DIR/fake-client.sh" "$PREFIX/sbin/psiphon-watchdog-holder"
"$PREFIX/sbin/psiphon-watchdog-holder" </dev/null >/dev/null 2>&1 &
holder_pid=$!
track_pid "$holder_pid"
mkdir -p "$RUN_DIR/watchdog.check.lock"
printf '%s\n' "$holder_pid" > "$RUN_DIR/watchdog.check.lock/pid"
curl_conf_set wan_cf_rc=7
curl_conf_set wan_gh_rc=7
run_watchdog
assert_rc "lock busy exits 75" 75 "$WD_RC"
assert_contains "lock busy diagnostic on stderr" "$(cat "$ROOT/err")" "another check is running"
assert_eq "watchdog.state unchanged on lock busy" "$(cat "$ROOT/state.before")" "$(cat "$STATE_FILE")"
assert_file_exists "other owner's lock kept" "$RUN_DIR/watchdog.check.lock"
assert_eq "no curl call on lock busy" "0" "$(count_calls 'call seq=')"
kill -TERM "$holder_pid" 2>/dev/null || true
wait_pid_gone "$holder_pid" 50 || true
# Leave the lock directory behind with a now-dead pid and re-run.
curl_conf_reset
curl_conf_set wan_cf_rc=7
curl_conf_set wan_gh_rc=7
run_watchdog
assert_rc "stale lock is recovered and check proceeds" 2 "$WD_RC"
assert_eq "stale lock run reaches UPSTREAM_DOWN" "UPSTREAM_DOWN" "$(kv_get "$STATE_FILE" state)"
assert_file_absent "stale check lock removed" "$RUN_DIR/watchdog.check.lock"

printf '\n--- watchdog lock is published atomically with metadata ---\n'
setup_watchdog_case
seed_core_state state=OK last_result=ok last_reason=ok last_success=1000000000 \
    last_exit_ip=203.0.113.77 last_country=DE slow_fail_count=3 generation=4
mkdir -p "$ROOT/raceln" "$ROOT/race"
REAL_LN=$(PATH="$BASE_PATH" command -v ln 2>/dev/null || true)
[ -n "$REAL_LN" ] || REAL_LN=/bin/ln
cat > "$ROOT/raceln/ln" <<EOF
#!/bin/sh
"$REAL_LN" "\$@"
_ln_rc=\$?
_ln_last=""
for _ln_arg in "\$@"; do _ln_last=\$_ln_arg; done
if [ "\$_ln_rc" -eq 0 ] && [ -n "\${WATCHDOG_TEST_LOCK:-}" ] && \\
   [ "\$_ln_last" = "\$WATCHDOG_TEST_LOCK" ] && \\
   [ -n "\${WATCHDOG_TEST_RACE_DIR:-}" ] && [ -d "\$WATCHDOG_TEST_RACE_DIR" ]; then
    : > "\$WATCHDOG_TEST_RACE_DIR/published"
    _li=0
    while [ ! -f "\$WATCHDOG_TEST_RACE_DIR/released" ] && [ "\$_li" -lt 30 ]; do
        sleep 1
        _li=\$((_li + 1))
    done
fi
exit \$_ln_rc
EOF
chmod 755 "$ROOT/raceln/ln"
_real_curl="$MOCK_CURL_DIR/curl"
cat > "$ROOT/raceln/curl" <<EOF
#!/bin/sh
if [ -n "\${WATCHDOG_TEST_CURL_DIR:-}" ] && [ -d "\$WATCHDOG_TEST_CURL_DIR" ] && \
   [ ! -f "\$WATCHDOG_TEST_CURL_DIR/curl_released" ]; then
    : > "\$WATCHDOG_TEST_CURL_DIR/curl_started"
    _ci=0
    while [ ! -f "\$WATCHDOG_TEST_CURL_DIR/curl_released" ] && [ "\$_ci" -lt 30 ]; do
        sleep 1
        _ci=\$((_ci + 1))
    done
fi
exec "$_real_curl" "\$@"
EOF
chmod 755 "$ROOT/raceln/curl"
curl_conf_reset
curl_conf_set wan_cf_rc=7
curl_conf_set wan_gh_rc=7
PATH="$ROOT/raceln:$PATH" \
    WATCHDOG_TEST_LOCK="$RUN_DIR/watchdog.check.lock" \
    WATCHDOG_TEST_RACE_DIR="$ROOT/race" \
    WATCHDOG_TEST_CURL_DIR="$ROOT/race" \
    "$WATCHDOG_BIN" > "$ROOT/out.race1" 2> "$ROOT/err.race1" &
_wd_race1=$!
track_pid "$_wd_race1"
if wait_for_file "$ROOT/race/published" 50; then
    pass "watchdog lock: publisher paused after atomic symlink creation"
else
    fail "watchdog lock: publisher paused after atomic symlink creation"
fi
_race_tok="$(readlink "$RUN_DIR/watchdog.check.lock" 2>/dev/null || true)"
case "$_race_tok" in
    "${_wd_race1}|"*"|watchdog")
        pass "watchdog lock: symlink carries complete PID/start/op metadata"
        ;;
    *)
        fail "watchdog lock: symlink carries complete PID/start/op metadata (got [$_race_tok])"
        ;;
esac
PATH="$ROOT/raceln:$PATH" "$WATCHDOG_BIN" > "$ROOT/out.race2" 2> "$ROOT/err.race2" &
_wd_race2=$!
track_pid "$_wd_race2"
sleep 2
assert_eq "watchdog lock: contender keeps first owner's lock" "$_race_tok" \
    "$(readlink "$RUN_DIR/watchdog.check.lock" 2>/dev/null || true)"
: > "$ROOT/race/released"
if wait_for_file "$ROOT/race/curl_started" 50; then
    pass "watchdog lock: publisher holds lock while parked in check"
else
    fail "watchdog lock: publisher holds lock while parked in check"
fi
wait "$_wd_race2" 2>/dev/null
_wd_race2_rc=$?
assert_rc "watchdog lock: contender exits 75 while owner is active" 75 "$_wd_race2_rc"
assert_contains "watchdog lock: contender reports active owner" \
    "$(cat "$ROOT/err.race2" 2>/dev/null)" "another check is running"
: > "$ROOT/race/curl_released"
wait "$_wd_race1" 2>/dev/null
_wd_race1_rc=$?
assert_rc "watchdog lock: publisher finishes its check after pause" 2 "$_wd_race1_rc"
assert_file_absent "watchdog lock: owner lock removed after check" \
    "$RUN_DIR/watchdog.check.lock"
assert_file_absent "watchdog lock: gate directory removed after check" \
    "$RUN_DIR/watchdog.check.lock.gate"

# ---------------------------------------------------------------------------
# Startup grace and missing process branches (no network, exit 4)
# ---------------------------------------------------------------------------
printf '\n--- startup grace and process checks ---\n'
setup_watchdog_case
settings_set STARTUP_GRACE_SEC 60
seed_core_state last_success=1000000000 last_exit_ip=203.0.113.77 last_country=DE \
    slow_fail_count=4 generation=1 last_wan_ok=1000000004
_now=$(date +%s)
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=0
updated=$_now
EOF
run_watchdog
assert_rc "client uptime grace exits 4" 4 "$WD_RC"
assert_eq "grace state STARTING" "STARTING" "$(kv_get "$STATE_FILE" state)"
assert_eq "grace last_result grace" "grace" "$(kv_get "$STATE_FILE" last_result)"
assert_contains "grace reason mentions remaining time" "$(kv_get "$STATE_FILE" last_reason)" "grace-"
assert_eq "grace preserves slow_fail_count" "4" "$(kv_get "$STATE_FILE" slow_fail_count)"
assert_eq "grace preserves last_success" "1000000000" "$(kv_get "$STATE_FILE" last_success)"
assert_eq "grace preserves exit IP" "203.0.113.77" "$(kv_get "$STATE_FILE" last_exit_ip)"
assert_eq "grace makes no network calls" "0" "$(count_calls 'call seq=')"

# Restore old supervisor.state and check missing client branch.
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=1
restarts=0
last_exit=
backoff=0
updated=$((_now - 600))
EOF
client_pid=$(cat "$RUN_DIR/client.pid")
kill -TERM "$client_pid" 2>/dev/null || true
wait_pid_gone "$client_pid" 50 || true
run_watchdog
assert_rc "missing client exits 4" 4 "$WD_RC"
assert_eq "missing client result" "client-not-running" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "missing client makes no network calls" "0" "$(count_calls 'call seq=')"

# Kill supervisor too: no-supervisor branch.
sup_pid=$(cat "$RUN_DIR/supervisor.pid")
kill -TERM "$sup_pid" 2>/dev/null || true
wait_pid_gone "$sup_pid" 50 || true
run_watchdog
assert_rc "missing supervisor exits 4" 4 "$WD_RC"
assert_eq "missing supervisor result" "no-supervisor" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "missing supervisor makes no network calls" "0" "$(count_calls 'call seq=')"

finish_tests
