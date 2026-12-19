#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: init daemon vs cron/disabled modes, start/stop idempotency,
# watchdog-start/stop/restart, stop ordering (watchdogd before supervisor),
# stop with supervisor already stopped, CLI watchdog on/off driving init.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_init() {
    "$INIT_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

install_order_mocks() {
    install_script "$TESTS_DIR/mock-order-proc.sh" "$PREFIX/sbin/psiphon-supervisor"
    install_script "$TESTS_DIR/mock-order-proc.sh" "$PREFIX/sbin/psiphon-watchdogd"
}

real_init_setup() {
    reset_runtime
    apply_fast_settings
    install_fake_client
    settings_set STARTUP_GRACE_SEC 60
}

# ---------------------------------------------------------------------------
# 1. Real init daemon mode: start (supervisor + watchdogd), idempotency,
#    status, stop, repeated stop; CLI start/stop delegate to init.
# ---------------------------------------------------------------------------
printf '\n--- init daemon mode start/status/stop and CLI start/stop ---\n'
real_init_setup
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 1
rm -f "$MOCK_CURL_DIR/calls.log"
run_init start
assert_rc "init start in daemon mode exits 0" 0 "$WD_RC"
assert_file_contains "init start reports supervisor started" "$ROOT/out" \
    "psiphon: started (supervisor PID"
assert_file_contains "init start reports watchdogd started" "$ROOT/out" \
    "watchdogd started"
wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
wait_for_file "$RUN_DIR/client.pid" 50 || true
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
if [ -r "$RUN_DIR/supervisor.pid" ] && [ -r "$RUN_DIR/client.pid" ] && \
   [ -r "$RUN_DIR/watchdogd.pid" ]; then
    pass "init wrote supervisor/client/watchdogd pidfiles"
    sup_pid=$(cat "$RUN_DIR/supervisor.pid")
    cli_pid=$(cat "$RUN_DIR/client.pid")
    wd_pid=$(cat "$RUN_DIR/watchdogd.pid")
    if test_pid_alive "$sup_pid"; then pass "supervisor alive after init start"; else fail "supervisor alive after init start"; fi
    if test_pid_alive "$cli_pid"; then pass "client alive after init start"; else fail "client alive after init start"; fi
    if test_pid_alive "$wd_pid"; then pass "watchdogd alive after init start"; else fail "watchdogd alive after init start"; fi
    assert_eq "watchdog lock contains daemon PID" "$wd_pid" \
        "$(cat "$RUN_DIR/watchdog.lock/pid")"
    assert_file_exists "supervisor.log exists" "$LOG_DIR/supervisor.log"
    assert_file_exists "watchdog.log exists" "$LOG_DIR/watchdog.log"
else
    fail "init wrote supervisor/client/watchdogd pidfiles"
    sup_pid=""
    cli_pid=""
    wd_pid=""
fi

run_init start
assert_rc "second init start is idempotent (exit 0)" 0 "$WD_RC"
assert_file_contains "second start reports supervisor already running" "$ROOT/out" \
    "already running"
assert_eq "supervisor PID unchanged after second start" "$sup_pid" \
    "$(cat "$RUN_DIR/supervisor.pid")"
assert_eq "watchdogd PID unchanged after second start" "$wd_pid" \
    "$(cat "$RUN_DIR/watchdogd.pid")"
assert_eq "client PID unchanged after second start" "$cli_pid" \
    "$(cat "$RUN_DIR/client.pid")"

run_init status
assert_rc "init status exits 0 with supervisor running" 0 "$WD_RC"
assert_file_contains "init status shows running supervisor" "$ROOT/out" \
    "psiphon: running (supervisor PID $sup_pid)"
assert_file_contains "init status shows client running" "$ROOT/out" \
    "client: running (PID $cli_pid)"
assert_file_contains "init status shows watchdogd running" "$ROOT/out" \
    "watchdogd: running (PID $wd_pid)"

rm -f "$MOCK_CURL_DIR/calls.log"
run_init stop
assert_rc "init stop exits 0" 0 "$WD_RC"
assert_file_contains "init stop reports stopping watchdogd" "$ROOT/out" \
    "stopping watchdogd (PID $wd_pid)"
assert_file_contains "init stop reports stopping supervisor" "$ROOT/out" \
    "stopping (supervisor PID $sup_pid)"
if wait_pid_gone "$wd_pid" 50; then pass "watchdogd stopped by init stop"; else fail "watchdogd stopped by init stop"; fi
if wait_pid_gone "$sup_pid" 50; then pass "supervisor stopped by init stop"; else fail "supervisor stopped by init stop"; fi
if wait_pid_gone "$cli_pid" 50; then pass "client stopped by init stop"; else fail "client stopped by init stop"; fi
assert_file_absent "watchdogd.pid removed" "$RUN_DIR/watchdogd.pid"
assert_file_absent "watchdog.lock removed" "$RUN_DIR/watchdog.lock"
assert_file_absent "supervisor.pid removed" "$RUN_DIR/supervisor.pid"
assert_file_absent "client.pid removed" "$RUN_DIR/client.pid"
assert_eq "init start/stop made no curl calls" "0" "$(count_calls 'call seq=')"

run_init stop
assert_rc "second init stop is idempotent (exit 0)" 0 "$WD_RC"
assert_file_contains "second stop reports watchdogd not running" "$ROOT/out" \
    "watchdogd not running"

# CLI start/stop delegate to init.
run_cli start
assert_rc "CLI start exits 0" 0 "$WD_RC"
assert_file_contains "CLI start delegates to init start" "$ROOT/out" \
    "psiphon: started (supervisor PID"
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
if [ -r "$RUN_DIR/watchdogd.pid" ] && test_pid_alive "$(cat "$RUN_DIR/watchdogd.pid")"; then
    pass "CLI start started watchdogd via init"
else
    fail "CLI start started watchdogd via init"
fi
run_cli stop
assert_rc "CLI stop exits 0" 0 "$WD_RC"
assert_file_contains "CLI stop delegates to init stop" "$ROOT/out" "psiphon: stopped"
if [ -r "$RUN_DIR/supervisor.pid" ]; then
    fail "CLI stop removed supervisor.pid"
else
    pass "CLI stop removed supervisor.pid"
fi

# CLI restart delegates to init restart.
printf '\n--- CLI restart delegates to init restart ---\n'
run_cli --help
assert_rc "CLI help exits 0" 0 "$WD_RC"
assert_file_contains "CLI usage lists restart" "$ROOT/out" "start|stop|restart|status"
run_cli start
assert_rc "CLI start before restart exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
wait_for_file "$RUN_DIR/client.pid" 50 || true
_old_sup=$(cat "$RUN_DIR/supervisor.pid")
_old_cli=$(cat "$RUN_DIR/client.pid")
run_cli restart
assert_rc "CLI restart exits 0" 0 "$WD_RC"
assert_file_contains "CLI restart stops via init" "$ROOT/out" "psiphon: stopped"
assert_file_contains "CLI restart starts via init" "$ROOT/out" \
    "psiphon: started (supervisor PID"
wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
wait_for_file "$RUN_DIR/client.pid" 50 || true
_new_sup=$(cat "$RUN_DIR/supervisor.pid")
_new_cli=$(cat "$RUN_DIR/client.pid")
assert_ne "CLI restart changed supervisor PID" "$_old_sup" "$_new_sup"
assert_ne "CLI restart changed client PID" "$_old_cli" "$_new_cli"
if wait_pid_gone "$_old_sup" 50; then
    pass "CLI restart stopped old supervisor"
else
    fail "CLI restart stopped old supervisor"
fi
if wait_pid_gone "$_old_cli" 50; then
    pass "CLI restart stopped old client"
else
    fail "CLI restart stopped old client"
fi
if test_pid_alive "$_new_sup" && test_pid_alive "$_new_cli"; then
    pass "CLI restart left new supervisor/client alive"
else
    fail "CLI restart left new supervisor/client alive"
fi
run_cli restart unexpected
assert_rc "CLI restart rejects extra arguments with rc 2" 2 "$WD_RC"
assert_file_contains "CLI restart usage error mentions restart" "$ROOT/err" "restart"
run_cli stop
assert_rc "CLI stop after restart exits 0" 0 "$WD_RC"
if wait_pid_gone "$_new_sup" 50 && wait_pid_gone "$_new_cli" 50; then
    pass "CLI stop after restart cleaned new processes"
else
    fail "CLI stop after restart cleaned new processes"
fi

# ---------------------------------------------------------------------------
# 2. Cron mode and disabled mode: daemon is never started
# ---------------------------------------------------------------------------
printf '\n--- init cron mode does not start daemon ---\n'
real_init_setup
settings_set WATCHDOG_MODE cron
settings_set WATCHDOG_ENABLED 1
rm -f "$MOCK_CURL_DIR/calls.log"
run_init start
assert_rc "init start in cron mode exits 0" 0 "$WD_RC"
assert_file_contains "cron mode start prints mode note" "$ROOT/out" "mode is cron"
assert_file_contains "cron mode start says watchdogd not started" "$ROOT/out" \
    "watchdogd not started"
wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
wait_for_file "$RUN_DIR/client.pid" 50 || true
assert_file_exists "cron mode supervisor started" "$RUN_DIR/supervisor.pid"
assert_file_exists "cron mode client started" "$RUN_DIR/client.pid"
assert_file_absent "cron mode no watchdogd.pid" "$RUN_DIR/watchdogd.pid"
assert_file_absent "cron mode no watchdog lock" "$RUN_DIR/watchdog.lock"
sup_pid=$(cat "$RUN_DIR/supervisor.pid")
run_init status
assert_rc "init status in cron mode exits 0" 0 "$WD_RC"
assert_file_contains "cron mode status shows watchdogd stopped" "$ROOT/out" \
    "watchdogd: stopped"
run_init watchdog-start
assert_rc "init watchdog-start in cron mode exits 0" 0 "$WD_RC"
assert_file_contains "watchdog-start in cron mode prints note" "$ROOT/out" \
    "watchdogd not started"
assert_file_absent "watchdog-start in cron mode starts no daemon" \
    "$RUN_DIR/watchdogd.pid"
run_init stop
assert_rc "cron mode init stop exits 0" 0 "$WD_RC"
if wait_pid_gone "$sup_pid" 50; then pass "cron mode supervisor stopped"; else fail "cron mode supervisor stopped"; fi
assert_eq "cron mode init operations made no curl calls" "0" "$(count_calls 'call seq=')"

printf '\n--- init disabled mode does not start daemon ---\n'
real_init_setup
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 0
run_init start
assert_rc "init start with watchdog disabled exits 0" 0 "$WD_RC"
assert_file_contains "disabled mode start prints disabled note" "$ROOT/out" \
    "watchdog disabled"
assert_file_exists "disabled mode supervisor started" "$RUN_DIR/supervisor.pid"
assert_file_absent "disabled mode no watchdogd.pid" "$RUN_DIR/watchdogd.pid"
assert_file_absent "disabled mode no watchdog lock" "$RUN_DIR/watchdog.lock"
run_init watchdog-start
assert_rc "init watchdog-start when disabled exits 0" 0 "$WD_RC"
assert_file_contains "watchdog-start when disabled prints note" "$ROOT/out" \
    "watchdog disabled"
assert_file_absent "watchdog-start when disabled starts no daemon" \
    "$RUN_DIR/watchdogd.pid"
run_init stop
assert_rc "disabled mode init stop exits 0" 0 "$WD_RC"

# ---------------------------------------------------------------------------
# 3. watchdog-start/stop/restart manage only the daemon
# ---------------------------------------------------------------------------
printf '\n--- init watchdog-start/stop/restart only manage watchdogd ---\n'
real_init_setup
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 1
run_init watchdog-start
assert_rc "init watchdog-start alone exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
wd1=$(cat "$RUN_DIR/watchdogd.pid")
if test_pid_alive "$wd1"; then pass "watchdog-start starts daemon"; else fail "watchdog-start starts daemon"; fi
assert_file_absent "watchdog-start does not start supervisor" "$RUN_DIR/supervisor.pid"
run_init watchdog-start
assert_rc "second watchdog-start exits 0" 0 "$WD_RC"
assert_file_contains "second watchdog-start says already running" "$ROOT/out" \
    "already running"
assert_eq "watchdog-start idempotent PID" "$wd1" "$(cat "$RUN_DIR/watchdogd.pid")"
run_init status
assert_rc "init status with supervisor stopped exits 1" 1 "$WD_RC"
assert_file_contains "init status shows daemon running without supervisor" \
    "$ROOT/out" "watchdogd: running (PID $wd1)"
run_init start
assert_rc "init start with daemon already running exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/supervisor.pid" 50 || true
wait_for_file "$RUN_DIR/client.pid" 50 || true
sup_pid=$(cat "$RUN_DIR/supervisor.pid")
cli_pid=$(cat "$RUN_DIR/client.pid")
assert_eq "init start keeps existing daemon PID" "$wd1" \
    "$(cat "$RUN_DIR/watchdogd.pid")"
run_init watchdog-stop
assert_rc "init watchdog-stop exits 0" 0 "$WD_RC"
if wait_pid_gone "$wd1" 50; then pass "watchdog-stop stops daemon"; else fail "watchdog-stop stops daemon"; fi
assert_file_absent "watchdog-stop removes daemon pidfile" "$RUN_DIR/watchdogd.pid"
assert_file_absent "watchdog-stop removes daemon lock" "$RUN_DIR/watchdog.lock"
if test_pid_alive "$sup_pid"; then pass "watchdog-stop leaves supervisor running"; else fail "watchdog-stop leaves supervisor running"; fi
if test_pid_alive "$cli_pid"; then pass "watchdog-stop leaves client running"; else fail "watchdog-stop leaves client running"; fi
run_init watchdog-stop
assert_rc "second watchdog-stop exits 0" 0 "$WD_RC"
assert_file_contains "second watchdog-stop says not running" "$ROOT/out" \
    "watchdogd not running"
if test_pid_alive "$sup_pid"; then pass "second watchdog-stop leaves supervisor running"; else fail "second watchdog-stop leaves supervisor running"; fi
run_init watchdog-start
assert_rc "watchdog-start after stop exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
wd2=$(cat "$RUN_DIR/watchdogd.pid")
assert_ne "watchdog-start starts new daemon PID" "$wd1" "$wd2"
if test_pid_alive "$wd2"; then pass "new daemon alive"; else fail "new daemon alive"; fi
assert_eq "watchdog-start leaves supervisor PID" "$sup_pid" \
    "$(cat "$RUN_DIR/supervisor.pid")"
run_init watchdog-restart
assert_rc "watchdog-restart exits 0" 0 "$WD_RC"
if wait_pid_gone "$wd2" 50; then pass "watchdog-restart stops old daemon"; else fail "watchdog-restart stops old daemon"; fi
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
wd3=$(cat "$RUN_DIR/watchdogd.pid")
assert_ne "watchdog-restart starts new daemon PID" "$wd2" "$wd3"
if test_pid_alive "$wd3"; then pass "restarted daemon alive"; else fail "restarted daemon alive"; fi
assert_eq "watchdog-restart leaves supervisor PID" "$sup_pid" \
    "$(cat "$RUN_DIR/supervisor.pid")"
assert_eq "watchdog-restart leaves client PID" "$cli_pid" \
    "$(cat "$RUN_DIR/client.pid")"
run_init stop
assert_rc "final init stop exits 0" 0 "$WD_RC"
if wait_pid_gone "$sup_pid" 50; then pass "final stop stops supervisor"; else fail "final stop stops supervisor"; fi
if wait_pid_gone "$wd3" 50; then pass "final stop stops daemon"; else fail "final stop stops daemon"; fi

# ---------------------------------------------------------------------------
# 4. Stop ordering observable via mock processes; stop with supervisor stopped
# ---------------------------------------------------------------------------
printf '\n--- init stop stops watchdogd before supervisor (mock order) ---\n'
reset_runtime
apply_fast_settings
install_fake_client
install_order_mocks
export ORDER_FILE="$ROOT/order.log"
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 1
run_init start
assert_rc "mock-order init start exits 0" 0 "$WD_RC"
if [ -r "$ORDER_FILE" ]; then
    _l1=$(sed -n '1p' "$ORDER_FILE")
    _l2=$(sed -n '2p' "$ORDER_FILE")
    assert_eq "start event 1 is supervisor" "psiphon-supervisor-start" "$_l1"
    assert_eq "start event 2 is watchdogd" "psiphon-watchdogd-start" "$_l2"
else
    fail "mock order file created on start"
fi
run_init stop
assert_rc "mock-order init stop exits 0" 0 "$WD_RC"
_wd_stop_line=$(awk '/^psiphon-watchdogd-stop$/{print NR; exit}' "$ORDER_FILE")
_sup_stop_line=$(awk '/^psiphon-supervisor-stop$/{print NR; exit}' "$ORDER_FILE")
if [ -n "$_wd_stop_line" ] && [ -n "$_sup_stop_line" ] && \
   [ "$_wd_stop_line" -lt "$_sup_stop_line" ]; then
    pass "stop order: watchdogd stopped before supervisor"
else
    fail "stop order: watchdogd stopped before supervisor (wd=$_wd_stop_line sup=$_sup_stop_line)"
fi
assert_file_absent "mock stop removed watchdogd.pid" "$RUN_DIR/watchdogd.pid"
assert_file_absent "mock stop removed watchdog.lock" "$RUN_DIR/watchdog.lock"
assert_file_absent "mock stop removed supervisor.pid" "$RUN_DIR/supervisor.pid"

printf '\n--- init stop with supervisor already stopped still stops watchdogd ---\n'
reset_runtime
apply_fast_settings
install_fake_client
install_order_mocks
export ORDER_FILE="$ROOT/order2.log"
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 1
run_init watchdog-start
assert_rc "watchdog-start for supervisor-stopped scenario exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
_wd_pid=$(cat "$RUN_DIR/watchdogd.pid")
if test_pid_alive "$_wd_pid"; then pass "daemon started without supervisor"; else fail "daemon started without supervisor"; fi
run_init stop
assert_rc "stop with supervisor already stopped exits 0" 0 "$WD_RC"
if wait_pid_gone "$_wd_pid" 50; then pass "stop without supervisor stops watchdogd"; else fail "stop without supervisor stops watchdogd"; fi
assert_file_contains "mock order logged watchdogd stop without supervisor" \
    "$ORDER_FILE" "psiphon-watchdogd-stop"
assert_file_absent "watchdogd.pid removed without supervisor" "$RUN_DIR/watchdogd.pid"
assert_file_absent "watchdog.lock removed without supervisor" "$RUN_DIR/watchdog.lock"

# ---------------------------------------------------------------------------
# 5. CLI watchdog on/off starts/stops daemon via init (daemon mode)
# ---------------------------------------------------------------------------
printf '\n--- CLI watchdog on/off drives init daemon start/stop ---\n'
reset_runtime
apply_fast_settings
install_fake_client
install_order_mocks
export ORDER_FILE="$ROOT/order_cli.log"
settings_set WATCHDOG_MODE daemon
settings_set WATCHDOG_ENABLED 0
run_cli watchdog on
assert_rc "CLI watchdog on (daemon mode) exits 0" 0 "$WD_RC"
assert_eq "CLI watchdog on enabled setting" "1" \
    "$(kv_get "$SETTINGS" WATCHDOG_ENABLED)"
assert_file_contains "CLI watchdog on starts daemon via init" \
    "$ORDER_FILE" "psiphon-watchdogd-start"
assert_file_not_contains "CLI watchdog on does not start supervisor" \
    "$ORDER_FILE" "psiphon-supervisor-start"
wait_for_file "$RUN_DIR/watchdogd.pid" 50 || true
_wd_pid=$(cat "$RUN_DIR/watchdogd.pid")
if test_pid_alive "$_wd_pid"; then pass "CLI watchdog on leaves daemon alive"; else fail "CLI watchdog on leaves daemon alive"; fi
run_cli watchdog off
assert_rc "CLI watchdog off exits 0" 0 "$WD_RC"
assert_eq "CLI watchdog off disabled setting" "0" \
    "$(kv_get "$SETTINGS" WATCHDOG_ENABLED)"
assert_file_contains "CLI watchdog off stops daemon via init" \
    "$ORDER_FILE" "psiphon-watchdogd-stop"
if wait_pid_gone "$_wd_pid" 50; then pass "CLI watchdog off stopped daemon"; else fail "CLI watchdog off stopped daemon"; fi
assert_file_absent "CLI watchdog off removed daemon pidfile" "$RUN_DIR/watchdogd.pid"
assert_file_absent "CLI watchdog off removed daemon lock" "$RUN_DIR/watchdog.lock"

finish_tests
