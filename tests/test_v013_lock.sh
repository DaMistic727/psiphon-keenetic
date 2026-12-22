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

printf '\n--- TOCTOU: paused stale check cannot delete replacement live lock ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
install_fake_client
mkdir -p "$ROOT/tmp" "$ROOT/racebin" "$ROOT/race"
REAL_PS=$(PATH="$BASE_PATH" command -v ps 2>/dev/null || true)
[ -n "$REAL_PS" ] || REAL_PS=/bin/ps
cat > "$ROOT/racebin/ps" <<'EOF'
#!/bin/sh
case " $* " in
    *" -p 999999 "*)
        if [ -n "${PSIPHON_TEST_RACE_DIR:-}" ] && [ -d "$PSIPHON_TEST_RACE_DIR" ]; then
            : > "$PSIPHON_TEST_RACE_DIR/reaper-paused"
            _ri=0
            while [ ! -f "$PSIPHON_TEST_RACE_DIR/continue" ] && [ "$_ri" -lt 30 ]; do
                sleep 1
                _ri=$((_ri + 1))
            done
        fi
        ;;
esac
exec "$PSIPHON_TEST_REAL_PS" "$@"
EOF
chmod 755 "$ROOT/racebin/ps"
ln -s "999999|linux:1|update" "$ROOT/tmp/psiphon.ops.lock"
PATH="$ROOT/racebin:$PATH" \
    PSIPHON_TEST_RACE_DIR="$ROOT/race" \
    PSIPHON_TEST_REAL_PS="$REAL_PS" \
    "$CLI_BIN" watchdog off > "$ROOT/out.race" 2> "$ROOT/err.race" &
_reaper_pid=$!
track_pid "$_reaper_pid"
if wait_for_file "$ROOT/race/reaper-paused" 50; then
    pass "TOCTOU: reaper paused after stale snapshot"
else
    fail "TOCTOU: reaper paused after stale snapshot"
fi
spawn_sleeper
_live_tok="$(start_token_for_pid "$SLEEPER_PID")"
rm -f "$ROOT/tmp/psiphon.ops.lock"
ln -s "${SLEEPER_PID}|${_live_tok}|update" "$ROOT/tmp/psiphon.ops.lock"
: > "$ROOT/race/continue"
wait "$_reaper_pid" 2>/dev/null
_reaper_rc=$?
assert_rc "TOCTOU: reaper does not steal replacement live lock" 1 "$_reaper_rc"
assert_file_contains "TOCTOU: reaper reports live replacement owner" "$ROOT/err.race" \
    "another operation is already running (PID $SLEEPER_PID, update)"
assert_eq "TOCTOU: live replacement lock intact" "${SLEEPER_PID}|${_live_tok}|update" \
    "$(readlink "$ROOT/tmp/psiphon.ops.lock" 2>/dev/null || true)"
if test_pid_alive "$SLEEPER_PID"; then
    pass "TOCTOU: replacement owner still alive"
else
    fail "TOCTOU: replacement owner still alive"
fi
assert_file_absent "TOCTOU: gate directory cleaned up" "$ROOT/tmp/psiphon.ops.lock.gate"
rm -f "$ROOT/tmp/psiphon.ops.lock" "$ROOT/race/continue"
kill "$SLEEPER_PID" 2>/dev/null || true
wait_pid_gone "$SLEEPER_PID" 30 || true

printf '\n--- concurrent recovery of stale lock and stale .reap marker ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
install_fake_client
mkdir -p "$ROOT/tmp"
ln -s "999999|linux:1|install" "$ROOT/tmp/psiphon.ops.lock"
ln -s "999998|linux:1|reap" "$ROOT/tmp/psiphon.ops.lock.reap"
_race_pids=""
for _ri in 1 2 3 4; do
    "$CLI_BIN" watchdog off > "$ROOT/out.race.$_ri" 2> "$ROOT/err.race.$_ri" &
    _rpid=$!
    track_pid "$_rpid"
    _race_pids="$_race_pids $_rpid"
done
_race_ok=0
_race_busy=0
_race_bad=0
for _rpid in $_race_pids; do
    wait "$_rpid" 2>/dev/null
    _rrc=$?
    case "$_rrc" in
        0) _race_ok=$((_race_ok + 1)) ;;
        1) _race_busy=$((_race_busy + 1)) ;;
        *) _race_bad=$((_race_bad + 1)) ;;
    esac
done
assert_eq "concurrent .reap recovery: no unexpected exit codes" 0 "$_race_bad"
if [ "$_race_ok" -ge 1 ]; then
    pass "concurrent .reap recovery: at least one operation succeeds"
else
    fail "concurrent .reap recovery: at least one operation succeeds (ok=$_race_ok busy=$_race_busy)"
fi
assert_file_contains "concurrent .reap recovery: settings updated" "$SETTINGS" "WATCHDOG_ENABLED=0"
assert_file_absent "concurrent .reap recovery: operation lock released" \
    "$ROOT/tmp/psiphon.ops.lock"
assert_file_absent "concurrent .reap recovery: stale reaper marker removed" \
    "$ROOT/tmp/psiphon.ops.lock.reap"
assert_file_absent "concurrent .reap recovery: gate directory cleaned up" \
    "$ROOT/tmp/psiphon.ops.lock.gate"

printf '\n--- stale gate claims are removed without blocking acquisition ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 1
install_fake_client
mkdir -p "$ROOT/tmp/psiphon.ops.lock.gate"
ln -s "choosing" "$ROOT/tmp/psiphon.ops.lock.gate/c.999999-linux_1"
ln -s "7" "$ROOT/tmp/psiphon.ops.lock.gate/t.999998-linux_1"
run_cli watchdog off
assert_rc "stale gate claims: operation succeeds" 0 "$WD_RC"
assert_file_contains "stale gate claims: settings updated" "$SETTINGS" "WATCHDOG_ENABLED=0"
assert_file_absent "stale gate claims: gate directory cleaned up" \
    "$ROOT/tmp/psiphon.ops.lock.gate"
assert_file_absent "stale gate claims: operation lock released" \
    "$ROOT/tmp/psiphon.ops.lock"

finish_tests
