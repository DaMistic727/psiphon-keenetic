#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.3): unified operation lock across CLI/init/watchdog/region,
# busy diagnostic, stale lock recovery (dead PID, reused PID with wrong start
# token, legacy directory metadata), nested CLI -> init re-entry and lock
# release after completion/failure.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

run_init() {
    "$INIT_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

start_token_for_pid() {
    _stfp_pid=$1
    if [ -r "/proc/$_stfp_pid/stat" ]; then
        _stfp_rest=$(sed 's/^.*) //' "/proc/$_stfp_pid/stat" 2>/dev/null)
        _stfp_start=$(printf '%s\n' "$_stfp_rest" | awk '{print $20}')
        printf 'linux:%s\n' "$_stfp_start"
    else
        _stfp_start=$(ps -o lstart= -p "$_stfp_pid" 2>/dev/null | tr -d ' \t\r\n')
        printf 'ps:%s\n' "$_stfp_start"
    fi
}

spawn_sleeper() {
    sleep 30 >/dev/null 2>&1 &
    SLEEPER_PID=$!
    track_pid "$SLEEPER_PID"
}

printf '\n--- busy lock blocks CLI mutations with clear diagnostic ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 0
install_fake_client
mkdir -p "$ROOT/tmp"
spawn_sleeper
_tok="$(start_token_for_pid "$SLEEPER_PID")"
ln -s "${SLEEPER_PID}|${_tok}|update" "$ROOT/tmp/psiphon.ops.lock"
_before_settings=$(cat "$SETTINGS")
for _cmd in "stop" "rotate" "region DE" "watchdog off"; do
    # shellcheck disable=SC2086  # fixed test command words
    run_cli $_cmd
    assert_rc "busy lock: psiphon $_cmd exits 1" 1 "$WD_RC"
    assert_file_contains "busy lock: psiphon $_cmd reports owner" "$ROOT/err" \
        "another operation is already running (PID $SLEEPER_PID, update)"
done
assert_eq "busy lock: settings bytes unchanged" "$_before_settings" "$(cat "$SETTINGS")"
assert_eq "busy lock: lock kept for live owner" "${SLEEPER_PID}|${_tok}|update" \
    "$(readlink "$ROOT/tmp/psiphon.ops.lock" 2>/dev/null || true)"
if test_pid_alive "$SLEEPER_PID"; then pass "busy lock: foreign sleeper alive"; else fail "busy lock: foreign sleeper alive"; fi
run_init stop
assert_rc "busy lock: init stop also exits 1" 1 "$WD_RC"
assert_file_contains "busy lock: init stop reports owner" "$ROOT/err" \
    "another operation is already running"
printf '\n--- spoofed PSIPHON_LOCK_HELD=1 does not bypass a live lock ---\n'
PSIPHON_LOCK_HELD=1 "$CLI_BIN" stop > "$ROOT/out" 2> "$ROOT/err"
WD_RC=$?
assert_rc "spoofed lock env still blocked by live owner" 1 "$WD_RC"
assert_file_contains "spoofed lock env reports real owner" "$ROOT/err" \
    "another operation is already running (PID $SLEEPER_PID, update)"
rm -f "$ROOT/tmp/psiphon.ops.lock"
kill "$SLEEPER_PID" 2>/dev/null || true
wait_pid_gone "$SLEEPER_PID" 30 || true

printf '\n--- stale lock with dead owner is reaped ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 0
install_fake_client
mkdir -p "$ROOT/tmp/psiphon.ops.lock"
printf '999999\n' > "$ROOT/tmp/psiphon.ops.lock/pid"
printf 'linux:1\n' > "$ROOT/tmp/psiphon.ops.lock/start"
printf 'install\n' > "$ROOT/tmp/psiphon.ops.lock/op"
run_cli start
assert_rc "stale directory lock: CLI start succeeds" 0 "$WD_RC"
assert_file_absent "stale directory lock removed" "$ROOT/tmp/psiphon.ops.lock"
if [ -r "$RUN_DIR/supervisor.pid" ] && test_pid_alive "$(cat "$RUN_DIR/supervisor.pid")"; then
    pass "stale lock: supervisor started"
else
    fail "stale lock: supervisor started"
fi
assert_file_absent "lock released after nested CLI/init start" "$ROOT/tmp/psiphon.ops.lock"
run_cli stop
assert_rc "CLI stop after stale recovery exits 0" 0 "$WD_RC"
assert_file_absent "lock released after stop" "$ROOT/tmp/psiphon.ops.lock"

printf '\n--- stale lock with reused live PID (wrong start token) is reaped ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
settings_set WATCHDOG_MODE cron
install_fake_client
mkdir -p "$ROOT/tmp"
spawn_sleeper
ln -s "${SLEEPER_PID}|ps:WRONG-START-TOKEN|install" "$ROOT/tmp/psiphon.ops.lock"
run_cli watchdog off
assert_rc "PID-reuse stale lock: watchdog off succeeds" 0 "$WD_RC"
assert_file_absent "PID-reuse stale lock removed" "$ROOT/tmp/psiphon.ops.lock"
if test_pid_alive "$SLEEPER_PID"; then
    pass "PID-reuse stale lock: reused-PID foreign process not killed"
else
    fail "PID-reuse stale lock: reused-PID foreign process not killed"
fi
assert_file_contains "PID-reuse stale lock: settings updated" "$SETTINGS" "WATCHDOG_ENABLED=0"
kill "$SLEEPER_PID" 2>/dev/null || true
wait_pid_gone "$SLEEPER_PID" 30 || true

printf '\n--- nested region -> rotate releases lock owned by outer CLI call ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 0
install_fake_client
run_cli start
assert_rc "region nested setup start exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/client.pid" 80 || true
run_cli region DE
assert_rc "region with running service rotates and exits 0" 0 "$WD_RC"
assert_file_contains "region saved DE" "$SETTINGS" 'EGRESS_REGION="DE"'
assert_file_absent "nested region/rotate released operation lock" \
    "$ROOT/tmp/psiphon.ops.lock"
run_cli stop
assert_rc "region nested stop exits 0" 0 "$WD_RC"

printf '\n--- malformed lock / stale reaper lock are treated as stale ---\n'
reset_runtime
apply_fast_settings
install_fake_client
mkdir -p "$ROOT/tmp"
: > "$ROOT/tmp/psiphon.ops.lock"
ln -s "999999|linux:1|reap" "$ROOT/tmp/psiphon.ops.lock.reap"
run_init start
assert_rc "malformed lock: init start succeeds" 0 "$WD_RC"
assert_file_absent "malformed lock removed" "$ROOT/tmp/psiphon.ops.lock"
assert_file_absent "stale reaper lock removed" "$ROOT/tmp/psiphon.ops.lock.reap"
run_init stop
assert_rc "malformed lock: init stop succeeds" 0 "$WD_RC"

printf '\n--- interrupted installer lock with SIGKILL leaves recoverable stale lock ---\n'
reset_runtime
apply_fast_settings
install_fake_client
mkdir -p "$ROOT/tmp"
# Lock owner that was SIGKILLed: dead PID with a stale start token.
ln -s "999998|linux:123|install" "$ROOT/tmp/psiphon.ops.lock"
run_cli start
assert_rc "dead-owner lock reaped by subsequent operation" 0 "$WD_RC"
assert_file_absent "dead-owner lock removed after recovery" "$ROOT/tmp/psiphon.ops.lock"
run_cli stop
assert_rc "cleanup stop after SIGKILL recovery" 0 "$WD_RC"

finish_tests
