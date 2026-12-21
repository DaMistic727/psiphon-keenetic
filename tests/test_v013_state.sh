#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.3 P1.1/P2): derived state model STOPPED/CONNECTED/CONNECTING/
# RECONNECTING/BACKOFF/UPSTREAM_DOWN/LOCAL_ERROR/UNKNOWN; stale or wrong-
# generation exit IP/country hidden from text and JSON; status --json valid
# stable JSON; status --strict; wait with timeout and transition; version
# manifest fields.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

setup_running_stack() {
    reset_runtime
    apply_fast_settings
    install_fake_client
    install_mock_supervisor
    seed_net_tcp loopback
    curl_conf_reset
    start_mock_stack
}

seed_fresh_ok_state() {
    _sfok_now=$(date +%s)
    seed_core_state \
        state="${1:-OK}" last_result=ok last_reason=ok \
        last_check="$_sfok_now" last_success="$_sfok_now" \
        last_exit_ip=203.0.113.9 last_country=US \
        last_google_country=US last_google_check=0 \
        slow_fail_count=0 generation="${2:-1}" \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=0 last_wan_ok="$_sfok_now" updated="$_sfok_now"
}

json_value() {
    python3 -c '
import json, sys
d = json.load(sys.stdin)
cur = d
for key in sys.argv[1].split("."):
    if isinstance(cur, list):
        cur = cur[int(key)]
    else:
        cur = cur.get(key)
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

printf '\n--- fresh matching check yields CONNECTED with verified exit ---\n'
setup_running_stack
seed_fresh_ok_state OK 1
run_cli status
assert_rc "fresh status exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "fresh status state CONNECTED" "$_out" "state     : CONNECTED"
assert_contains "fresh status tunnel connected" "$_out" "tunnel    : connected"
assert_contains "fresh status shows verified exit IP/country" "$_out" \
    "exit_ip=203.0.113.9 country=US"
assert_contains "fresh status shows next command" "$_out" "next      : psiphon check"
assert_contains "fresh status still has legacy service line" "$_out" \
    "service   : running (supervisor PID"
assert_file_absent "status does not create operation lock" "$ROOT/tmp/psiphon.ops.lock"
run_cli status --strict
assert_rc "status --strict exits 0 for CONNECTED" 0 "$WD_RC"
run_cli status --json
assert_rc "status --json exits 0" 0 "$WD_RC"
if json_validate "$ROOT/out"; then
    pass "status --json output is valid JSON"
else
    fail "status --json output is valid JSON"
fi
assert_eq "json state CONNECTED" "CONNECTED" "$(json_value state 2>/dev/null || true)"
assert_eq "json service running true" "true" "$(json_value service.running 2>/dev/null || true)"
assert_eq "json client running true" "true" "$(json_value client.running 2>/dev/null || true)"
assert_eq "json tunnel verified true" "true" "$(json_value tunnel.verified 2>/dev/null || true)"
assert_eq "json tunnel exit_ip" "203.0.113.9" "$(json_value tunnel.exit_ip 2>/dev/null || true)"
assert_eq "json tunnel country" "US" "$(json_value tunnel.country 2>/dev/null || true)"
assert_eq "json tunnel generation" "1" "$(json_value tunnel.generation 2>/dev/null || true)"
assert_eq "json schema_version" "1" "$(json_value schema_version 2>/dev/null || true)"

printf '\n--- stale check hides exit IP/country in text and JSON ---\n'
seed_core_state \
    state=OK last_result=ok last_reason=ok \
    last_check=1000000001 last_success=1000000000 \
    last_exit_ip=203.0.113.9 last_country=US \
    last_google_country=US last_google_check=0 \
    slow_fail_count=0 generation=1 \
    rotation_performed=0 rotation_suppressed=0 \
    last_rotation_at=0 last_wan_ok=1000000004 updated=1000000005
run_cli status
assert_rc "stale status still exits 0 while supervisor running" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "stale status tunnel unverified" "$_out" "tunnel    : unverified"
assert_contains "stale status exit unverified" "$_out" "exit      : unverified"
assert_not_contains "stale status hides old IP" "$_out" "203.0.113.9"
assert_not_contains "stale status hides old country" "$_out" "last_country=US"
assert_eq "stale status derived state UNKNOWN" "UNKNOWN" \
    "$(printf '%s\n' "$_out" | sed -n 's/^state     : //p' | head -n 1)"
run_cli status --json
if json_validate "$ROOT/out"; then pass "stale JSON valid"; else fail "stale JSON valid"; fi
assert_eq "stale json state" "UNKNOWN" "$(json_value state 2>/dev/null || true)"
assert_eq "stale json tunnel verified false" "false" "$(json_value tunnel.verified 2>/dev/null || true)"
assert_eq "stale json tunnel stale true" "true" "$(json_value tunnel.stale 2>/dev/null || true)"
assert_eq "stale json exit_ip null" "null" "$(json_value tunnel.exit_ip 2>/dev/null || true)"
assert_eq "stale json country null" "null" "$(json_value tunnel.country 2>/dev/null || true)"
run_cli status --strict
assert_rc "status --strict exits 1 when not CONNECTED" 1 "$WD_RC"

printf '\n--- generation mismatch hides exit IP even for a recent check ---\n'
printf '2\n' > "$RUN_DIR/generation"
seed_fresh_ok_state OK 1
run_cli status --json
assert_eq "generation mismatch state not CONNECTED" "UNKNOWN" \
    "$(json_value state 2>/dev/null || true)"
assert_eq "generation mismatch exit_ip hidden" "null" \
    "$(json_value tunnel.exit_ip 2>/dev/null || true)"
printf '1\n' > "$RUN_DIR/generation"

printf '\n--- state mapping for watchdog and supervisor failures ---\n'
_seed_var_state() {
    _svs_state=$1
    _svs_result=$2
    _svs_reason=$3
    _now=$(date +%s)
    seed_core_state \
        state="$_svs_state" last_result="$_svs_result" last_reason="$_svs_reason" \
        last_check="$_now" last_success=1000000000 \
        last_exit_ip=203.0.113.9 last_country=US \
        slow_fail_count=0 generation=1 \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=0 last_wan_ok="$_now" updated="$_now"
}
_seed_var_state STARTING starting grace-10s
run_cli status --json
assert_eq "STARTING maps to CONNECTING" "CONNECTING" "$(json_value state 2>/dev/null || true)"
assert_eq "CONNECTING exit_ip null" "null" "$(json_value tunnel.exit_ip 2>/dev/null || true)"
_seed_var_state UPSTREAM_DOWN upstream-down curl-rc-7
run_cli status --json
assert_eq "UPSTREAM_DOWN maps to UPSTREAM_DOWN" "UPSTREAM_DOWN" "$(json_value state 2>/dev/null || true)"
assert_eq "UPSTREAM_DOWN last_error" "curl-rc-7" "$(json_value last_error 2>/dev/null || true)"
_seed_var_state LOCAL_ERROR local-error curl-rc-60
run_cli status --json
assert_eq "LOCAL_ERROR maps to LOCAL_ERROR" "LOCAL_ERROR" "$(json_value state 2>/dev/null || true)"
assert_eq "LOCAL_ERROR exit_ip still hidden" "null" "$(json_value tunnel.exit_ip 2>/dev/null || true)"
_seed_var_state BACKOFF tunnel-dead http-500
run_cli status --json
assert_eq "watchdog BACKOFF maps to BACKOFF" "BACKOFF" "$(json_value state 2>/dev/null || true)"

now_sup=$(date +%s)
cat > "$RUN_DIR/supervisor.state" <<EOF
state=backoff
generation=1
restarts=3
last_exit=1
backoff=20
started=$((now_sup - 100))
client_started=0
updated=$now_sup
EOF
run_cli status --json
assert_eq "supervisor backoff maps to BACKOFF" "BACKOFF" "$(json_value state 2>/dev/null || true)"
assert_eq "supervisor backoff restarts" "3" "$(json_value service.restarts 2>/dev/null || true)"
assert_eq "supervisor backoff last_error" "client-exit-1" "$(json_value last_error 2>/dev/null || true)"

printf '\n--- STOPPED state and JSON purity ---\n'
reset_runtime
apply_fast_settings
install_mock_supervisor
seed_net_tcp no
run_cli status --json
assert_rc "stopped status --json exits 1" 1 "$WD_RC"
if json_validate "$ROOT/out"; then
    pass "stopped status --json is valid JSON with no extra text"
else
    fail "stopped status --json is valid JSON with no extra text"
fi
assert_eq "stopped json state" "STOPPED" "$(json_value state 2>/dev/null || true)"
assert_eq "stopped json service.running false" "false" "$(json_value service.running 2>/dev/null || true)"
run_cli status --strict
assert_rc "stopped status --strict exits 1" 1 "$WD_RC"
run_cli status --bogus
assert_rc "status unknown option rc2" 2 "$WD_RC"

printf '\n--- status --json stays valid with malformed settings and state ---\n'
reset_runtime
apply_fast_settings
install_fake_client
install_mock_supervisor
seed_net_tcp loopback
start_mock_stack
cat > "$SETTINGS" <<'EOF'
EGRESS_REGION=bad
SOCKS_PORT=notaport
HTTP_ENABLED=maybe
HTTP_PORT=xyz
CHECK_INTERVAL_SEC=nope
RETRY_INTERVAL_SEC=also-nope
WATCHDOG_ENABLED=weird
WATCHDOG_MODE="with \"quote\" \\\\ slash"
GOMEMLIMIT="64MiB"
EOF
cat > "$RUN_DIR/supervisor.state" <<'EOF'
state=running
generation=notnum
restarts=bad
last_exit=notnum
backoff=oops
started=bad
updated=bad
EOF
run_cli status --json
assert_rc "malformed settings status --json exits 0 while supervisor alive" 0 "$WD_RC"
if json_validate "$ROOT/out"; then
    pass "malformed settings status --json remains valid JSON"
else
    fail "malformed settings status --json remains valid JSON"
fi
assert_eq "malformed settings listener.port null" "null" \
    "$(json_value listener.port 2>/dev/null || true)"
assert_eq "malformed settings service.last_exit null" "null" \
    "$(json_value service.last_exit 2>/dev/null || true)"
_wd_mode_val="$(json_value watchdog.mode 2>/dev/null || true)"
case "$_wd_mode_val" in
    *quote*slash*) pass "malformed settings watchdog mode string survives JSON escaping" ;;
    *) fail "malformed settings watchdog mode string survives JSON escaping (got [$_wd_mode_val])" ;;
esac

printf '\n--- psiphon wait transition and timeout ---\n'
setup_running_stack
_now=$(date +%s)
seed_core_state \
    state=STARTING last_result=starting last_reason=grace-5s \
    last_check="$_now" last_success=0 last_exit_ip= last_country= \
    slow_fail_count=0 generation=1 rotation_performed=0 \
    rotation_suppressed=0 last_rotation_at=0 last_wan_ok=0 updated="$_now"
"$CLI_BIN" wait --timeout 8 --interval 1 > "$ROOT/wait.out" 2> "$ROOT/wait.err" &
_wait_pid=$!
track_pid "$_wait_pid"
sleep 1
seed_fresh_ok_state OK 1
wait "$_wait_pid"
WD_RC=$?
assert_rc "wait succeeds after tunnel becomes CONNECTED" 0 "$WD_RC"
assert_file_contains "wait prints connected result" "$ROOT/wait.out" \
    "tunnel connected"
assert_file_contains "wait prints verified exit country" "$ROOT/wait.out" "country=US"

_now=$(date +%s)
seed_core_state \
    state=STARTING last_result=starting last_reason=grace-5s \
    last_check="$_now" last_success=0 last_exit_ip= last_country= \
    slow_fail_count=0 generation=1 rotation_performed=0 \
    rotation_suppressed=0 last_rotation_at=0 last_wan_ok=0 updated="$_now"
run_cli wait --timeout 1 --interval 1
assert_rc "wait timeout exits 1" 1 "$WD_RC"
assert_file_contains "wait timeout explains state" "$ROOT/err" "timeout after 1s"
reset_runtime
run_cli wait --timeout 3 --interval 1
assert_rc "wait on stopped service exits 1" 1 "$WD_RC"
assert_file_contains "wait on stopped service explains" "$ROOT/err" "service is stopped"
run_cli wait --timeout abc
assert_rc "wait invalid timeout exits 2" 2 "$WD_RC"
run_cli wait --interval 0
assert_rc "wait invalid interval exits 2" 2 "$WD_RC"

printf '\n--- psiphon version shows project/upstream/Go manifest ---\n'
reset_runtime
mkdir -p "$PREFIX/lib/psiphon/0.1.3"
printf '0.1.3\n' > "$PREFIX/lib/psiphon/current"
cat > "$PREFIX/lib/psiphon/0.1.3/manifest" <<'EOF'
FORMAT_VERSION=1
PACKAGE_VERSION=0.1.3
UPSTREAM_TAG=v2.0.44
UPSTREAM_SHA=97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21
UPSTREAM_REV=97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21
ARCH=aarch64
GO_VERSION=go1.24.0
BUILD_DATE=2026-01-01T00:00:00Z
EOF
run_cli version
assert_rc "version exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
assert_contains "version project version" "$_out" "project       : psiphon-keenetic 0.1.3"
assert_contains "version upstream tag" "$_out" "upstream tag  : v2.0.44"
assert_contains "version upstream sha" "$_out" \
    "upstream sha  : 97c7eb11de4e7f5ebb3cfe7ee4c823764ca6aa21"
assert_contains "version Go toolchain" "$_out" "go toolchain  : go1.24.0"
assert_contains "version arch" "$_out" "arch          : aarch64"

finish_tests
