#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2012  # ls -i / ls -ld are portable for inode/mode checks
# shellcheck disable=SC2009  # intentional ps output check for leaked project processes
# Coverage (v0.1.3 P0.3): log rotation by the supervisor with watchdog
# disabled; inode preserved and open O_APPEND writers keep working; LOG_MAX_KB
# / LOG_KEEP_KB and clamp honored; rotation still truncates when .1 cannot be
# written (simulates full tmpfs); no watchdogd or extra daemon started.
TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

file_inode() {
    ls -i "$1" 2>/dev/null | awk '{print $1}'
}

file_size() {
    wc -c < "$1" 2>/dev/null | tr -d ' \t\r\n'
}

wait_rotated_bounded() {
    _wrb_file=$1
    _wrb_max=$2
    _wrb_i=0
    while [ "$_wrb_i" -lt 80 ]; do
        if [ -f "${_wrb_file}.1" ] && [ "$(file_size "$_wrb_file")" -le "$_wrb_max" ]; then
            return 0
        fi
        sleep 0.2
        _wrb_i=$((_wrb_i + 1))
    done
    return 1
}

printf '\n--- watchdog disabled: supervisor rotates logs, writer fd stays valid ---\n'
reset_runtime
apply_fast_settings
settings_set WATCHDOG_ENABLED 0
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 1
install_fake_client
PSIPHON_LOG_ROTATE_INTERVAL=1 "$INIT_BIN" start > "$ROOT/out" 2> "$ROOT/err"
assert_rc "start with watchdog disabled exits 0" 0 "$WD_RC"
wait_for_file "$RUN_DIR/supervisor.pid" 80 || true
wait_for_file "$RUN_DIR/client.pid" 80 || true
assert_file_absent "watchdog disabled: no watchdogd pidfile" "$RUN_DIR/watchdogd.pid"

_sup_pid=$(cat "$RUN_DIR/supervisor.pid")
_cli_pid=$(cat "$RUN_DIR/client.pid")
: > "$LOG_DIR/client.log"
exec 9>> "$LOG_DIR/client.log"
_inode_before=$(file_inode "$LOG_DIR/client.log")
(
    _i=0
    while [ "$_i" -lt 30 ]; do
        awk 'BEGIN { for (j = 0; j < 500; j++) printf "x" }' >&9
        printf '\n' >&9
        _i=$((_i + 1))
        sleep 0.1
    done
) &
_writer_pid=$!
track_pid "$_writer_pid"
wait_pid_gone "$_writer_pid" 100 || true
if wait_rotated_bounded "$LOG_DIR/client.log" 2048; then
    pass "supervisor rotated client.log while watchdog disabled"
else
    fail "supervisor rotated client.log while watchdog disabled (size=$(file_size "$LOG_DIR/client.log" 2>/dev/null) .1=$(file_size "$LOG_DIR/client.log.1" 2>/dev/null))"
fi
assert_eq "rotation preserves active log inode" "$_inode_before" \
    "$(file_inode "$LOG_DIR/client.log")"
_keep_size=$(file_size "$LOG_DIR/client.log.1")
assert_num_le "client.log.1 bounded by LOG_KEEP_KB" "${_keep_size:-999999}" 1024
printf 'AFTER-OPEN-FD-MARKER\n' >&9
exec 9>&-
_after_visible=0
if grep -F -q "AFTER-OPEN-FD-MARKER" "$LOG_DIR/client.log" 2>/dev/null || \
   grep -F -q "AFTER-OPEN-FD-MARKER" "$LOG_DIR/client.log.1" 2>/dev/null; then
    _after_visible=1
fi
assert_eq "writes through old O_APPEND fd are not lost" "1" "$_after_visible"
assert_file_absent "no extra log-rotator daemon or watchdogd started" "$RUN_DIR/watchdogd.pid"
assert_eq "USR2 log ticks did not restart client" "$_cli_pid" \
    "$(cat "$RUN_DIR/client.pid" 2>/dev/null || true)"
assert_eq "USR2 log ticks did not change supervisor" "$_sup_pid" \
    "$(cat "$RUN_DIR/supervisor.pid" 2>/dev/null || true)"
assert_eq "USR2 log ticks did not increment restarts" "0" \
    "$(kv_get "$RUN_DIR/supervisor.state" restarts 2>/dev/null || true)"
# Let several timer intervals pass while the client stays alive.
sleep 2.2
assert_eq "multiple timer ticks leave client PID unchanged" "$_cli_pid" \
    "$(cat "$RUN_DIR/client.pid" 2>/dev/null || true)"
assert_eq "multiple timer ticks keep restarts at zero" "0" \
    "$(grep '^restarts=' "$RUN_DIR/supervisor.state" | head -n 1 | cut -d= -f2)"

printf '\n--- LOG_KEEP_KB clamped to LOG_MAX_KB by supervisor rotation ---\n'
settings_set LOG_MAX_KB 1
settings_set LOG_KEEP_KB 5
awk 'BEGIN { for (i = 0; i < 3000; i++) printf "y" }' >> "$LOG_DIR/client.log"
if wait_rotated_bounded "$LOG_DIR/client.log" 1024; then
    pass "supervisor rotation handled LOG_KEEP_KB > LOG_MAX_KB"
else
    fail "supervisor rotation handled LOG_KEEP_KB > LOG_MAX_KB"
fi
assert_num_le "clamped .1 size <= 1024 bytes" "$(file_size "$LOG_DIR/client.log.1")" 1024

printf '\n--- .1 unwritable fallback truncates active log (tmpfs full case) ---\n'
rm -f "$LOG_DIR/client.log.1"
mkdir "$LOG_DIR/client.log.1"
: > "$LOG_DIR/client.log"
awk 'BEGIN { for (i = 0; i < 4096; i++) printf "z" }' >> "$LOG_DIR/client.log"
_rot_i=0
_truncated=0
while [ "$_rot_i" -lt 80 ]; do
    if [ "$(file_size "$LOG_DIR/client.log")" -le 1024 ]; then
        _truncated=1
        break
    fi
    sleep 0.2
    _rot_i=$((_rot_i + 1))
done
assert_eq "active log truncated even when .1 cannot be replaced" "1" "$_truncated"
rmdir "$LOG_DIR/client.log.1"

"$INIT_BIN" stop > "$ROOT/out" 2> "$ROOT/err"
assert_rc "stop after log rotation test exits 0" 0 "$WD_RC"
sleep 0.3
_leftover="$(ps -eo pid=,args= 2>/dev/null | grep -F "$ROOT/opt/sbin/psiphon-" | grep -v -F 'grep -F' || true)"
assert_eq "no supervisor/client/timer processes left after stop" "" "$_leftover"
finish_tests
