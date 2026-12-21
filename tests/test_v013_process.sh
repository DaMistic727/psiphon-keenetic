#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (v0.1.3 P1.4): PID files carry process start tokens; exact argv
# identity validation rejects substring/argument-only matches and reused PIDs;
# orphan client/watchdogd/versioned processes are found and stopped without
# touching unrelated processes; uninstall leaves foreign processes alone.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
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

spawn_foreign_with_arg() {
    _sfwa_path=$1
    "$TEST_SHELL_BIN" -c 'sleep 120' "$_sfwa_path" </dev/null >/dev/null 2>&1 &
    FOREIGN_PID=$!
    track_pid "$FOREIGN_PID"
}

printf '\n--- running service records start tokens ---\n'
p3_reset_installed_root
assert_rc "process test baseline install exits 0" 0 "$WD_RC"
_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
assert_file_exists "supervisor.pid.start written" "$P3_RUN_DIR/supervisor.pid.start"
assert_file_exists "client.pid.start written" "$P3_RUN_DIR/client.pid.start"
assert_file_exists "watchdogd.pid.start written" "$P3_RUN_DIR/watchdogd.pid.start"
assert_eq "supervisor start token matches live process" \
    "$(start_token_for_pid "$_sup")" \
    "$(cat "$P3_RUN_DIR/supervisor.pid.start" 2>/dev/null || true)"
assert_eq "client start token matches live process" \
    "$(start_token_for_pid "$_cli")" \
    "$(cat "$P3_RUN_DIR/client.pid.start" 2>/dev/null || true)"
assert_eq "watchdogd start token matches live process" \
    "$(start_token_for_pid "$_wd")" \
    "$(cat "$P3_RUN_DIR/watchdogd.pid.start" 2>/dev/null || true)"

printf '\n--- foreign process with project path as argument is never killed ---\n'
spawn_foreign_with_arg "$P3_PREFIX/sbin/psiphon-supervisor"
_foreign_arg=$FOREIGN_PID
p3_run_cli stop
assert_rc "stop succeeds with foreign path-argument process running" 0 "$WD_RC"
assert_service_stopped "after stop"
if test_pid_alive "$_foreign_arg"; then
    pass "stop did not kill foreign process with path argument"
else
    fail "stop did not kill foreign process with path argument"
fi
run_init_stop_rc=0
PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
    "$TEST_SHELL_BIN" "$P3_INIT" stop >/dev/null 2>&1 || run_init_stop_rc=$?
assert_rc "repeated init stop succeeds" 0 "$run_init_stop_rc"
if test_pid_alive "$_foreign_arg"; then
    pass "init stop did not kill foreign process with path argument"
else
    fail "init stop did not kill foreign process with path argument"
fi
kill "$_foreign_arg" 2>/dev/null || true
wait_pid_gone "$_foreign_arg" 30 || true

printf '\n--- stale PID file pointing to reused foreign PID is ignored ---\n'
"$TEST_SHELL_BIN" -c 'sleep 30' </dev/null >/dev/null 2>&1 &
_foreign=$!
track_pid "$_foreign"
printf '%s\n' "$_foreign" > "$P3_RUN_DIR/supervisor.pid"
printf '%s\n' "$(start_token_for_pid "$_foreign")" > "$P3_RUN_DIR/supervisor.pid.start"
p3_run_cli status
assert_rc "status treats reused foreign PID as stopped" 1 "$WD_RC"
assert_contains "status reports service stopped for reused PID" "$(cat "$ROOT/out")" \
    "service   : stopped"
p3_run_cli stop
assert_rc "stop ignores reused foreign PID" 0 "$WD_RC"
if test_pid_alive "$_foreign"; then
    pass "reused foreign PID was not killed"
else
    fail "reused foreign PID was not killed"
fi
assert_file_absent "stale supervisor pidfile cleaned" "$P3_RUN_DIR/supervisor.pid"
assert_file_absent "stale supervisor start token cleaned" "$P3_RUN_DIR/supervisor.pid.start"
kill "$_foreign" 2>/dev/null || true
wait_pid_gone "$_foreign" 30 || true

printf '\n--- wrong start token makes status distrust matching cmdline process ---\n'
"$P3_PREFIX/sbin/psiphon-tunnel-core" -config token-mismatch </dev/null >/dev/null 2>&1 &
_tok_proc=$!
track_pid "$_tok_proc"
printf '%s\n' "$_tok_proc" > "$P3_RUN_DIR/client.pid"
printf 'ps:WRONG-TOKEN\n' > "$P3_RUN_DIR/client.pid.start"
p3_run_cli status
assert_rc "status stopped with mismatched client start token" 1 "$WD_RC"
assert_not_contains "status does not report client running on token mismatch" \
    "$(cat "$ROOT/out")" "client    : running"
kill -TERM "$_tok_proc" 2>/dev/null || true
wait_pid_gone "$_tok_proc" 30 || true
rm -f "$P3_RUN_DIR/client.pid" "$P3_RUN_DIR/client.pid.start"

printf '\n--- startup sweeps orphan client/watchdogd/versioned processes ---\n'
p3_run_cli start >/dev/null 2>&1 || true
assert_service_running "restarted service before orphan test"
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
p3_stop_service
for _p in "$_old_sup" "$_old_cli" "$_old_wd"; do
    [ -z "$_p" ] || wait_pid_gone "$_p" 80 || true
done
# Untracked orphan client (no PID file) and untracked versioned orphan.
"$P3_PREFIX/sbin/psiphon-tunnel-core" -config orphan-cli </dev/null >/dev/null 2>&1 &
_orphan_cli=$!
track_pid "$_orphan_cli"
mkdir -p "$P3_LIB_DIR/0.1.0/sbin"
"$P3_LIB_DIR/0.1.0/sbin/psiphon-tunnel-core" -config orphan-versioned </dev/null >/dev/null 2>&1 &
_orphan_ver=$!
track_pid "$_orphan_ver"
rm -f "$P3_RUN_DIR/client.pid" "$P3_RUN_DIR/client.pid.start"
p3_run_cli start
assert_rc "start succeeds while sweeping orphans" 0 "$WD_RC"
if wait_pid_gone "$_orphan_cli" 80; then
    pass "orphan client without PID file stopped on start"
else
    fail "orphan client without PID file stopped on start"
fi
if wait_pid_gone "$_orphan_ver" 80; then
    pass "orphan versioned binary stopped on start"
else
    fail "orphan versioned binary stopped on start"
fi
assert_service_running "new service running after orphan sweep"

printf '\n--- standalone uninstall ignores foreign substring process ---\n'
p3_prepare_cli_copy || exit 1
spawn_foreign_with_arg "$P3_PREFIX/sbin/psiphon-supervisor"
_foreign_un=$FOREIGN_PID
run_standalone_uninstall() {
    PSIPHON_ROOT="$ROOT" PATH="$P3_MOCKBIN:$P3_MOCKCURLBIN:$BASE_PATH" \
        "$TEST_SHELL_BIN" "$REPO_DIR/uninstall.sh" --yes \
        < /dev/null > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
}
run_standalone_uninstall
assert_rc "standalone uninstall exits 0" 0 "$WD_RC"
assert_contains "standalone uninstall reports complete removal" "$(combined_output)" \
    "uninstalled completely"
if test_pid_alive "$_foreign_un"; then
    pass "standalone uninstall left foreign path-argument process alive"
else
    fail "standalone uninstall left foreign path-argument process alive"
fi
assert_path_gone "uninstall removed lib dir" "$P3_LIB_DIR"
assert_path_gone "uninstall removed runtime dir" "$ROOT/tmp/psiphon"

finish_tests
