#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# Coverage: watchdogd scheduler (backoff ladder, hourly cap, embargo,
# suppressed/allowed branches, hour rollover, rc 75/content, disabled --once)
# and long-running daemon initial grace/signals/daemon lock.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

core_conf_reset() {
    mkdir -p "$MOCK_CORE_DIR"
    cat > "$MOCK_CORE_DIR/conf" <<'EOF'
core_exit=0
core_state=OK
core_result=ok
core_reason=ok
core_rot_performed=0
core_rot_suppressed=0
core_auto_suppress=0
core_mode=quick
core_wait_sleep=1
core_no_rot_state=BACKOFF
core_no_rot_exit=1
core_no_rot_result=denied-country
core_no_rot_reason=denied-RU
EOF
    rm -f "$MOCK_CORE_DIR/calls.log" "$MOCK_CORE_DIR/started.marker" \
        "$MOCK_CORE_DIR/terminated.marker"
}

core_conf_set() {
    printf '%s\n' "$1" >> "$MOCK_CORE_DIR/conf"
}

core_calls() {
    count_in_file "$MOCK_CORE_DIR/calls.log" "argc="
}

last_core_call() {
    if [ -r "$MOCK_CORE_DIR/calls.log" ]; then
        tail -n 1 "$MOCK_CORE_DIR/calls.log"
    else
        printf '\n'
    fi
}

current_hour() {
    _ch_now=$(date +%s)
    printf '%s\n' "$((_ch_now - _ch_now % 3600))"
}

setup_daemon_case() {
    reset_runtime
    install_mock_core
    apply_fast_settings
    settings_set WATCHDOG_ENABLED 1
    settings_set WATCHDOG_MODE daemon
    settings_set CHECK_INTERVAL_SEC 123
    settings_set RETRY_INTERVAL_SEC 11
    settings_set STARTUP_GRACE_SEC 1
    settings_set MAX_ROTATIONS_PER_HOUR 10
    core_conf_reset
}

run_once() {
    "$WATCHDOGD_BIN" --once > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

# ---------------------------------------------------------------------------
# Backoff ladder 60 -> 120 -> 300 -> 600 -> 900 (capped at stage 5)
# ---------------------------------------------------------------------------
printf '\n--- scheduler rotation backoff ladder ---\n'
setup_daemon_case
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=1
core_conf_set core_rot_suppressed=0
core_conf_set core_result=denied-country
core_conf_set core_reason=denied-RU
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=0 backoff_stage=0 \
    backoff_until=0 next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0

for _stage in 1 2 3 4 5; do
    case "$_stage" in
        1) _exp=60 ;;
        2) _exp=120 ;;
        3) _exp=300 ;;
        4) _exp=600 ;;
        *) _exp=900 ;;
    esac
    kv_set "$DAEMON_STATE" backoff_until 0
    run_once
    _updated=$(kv_get "$DAEMON_STATE" updated)
    _delay=$(kv_get "$DAEMON_STATE" last_delay_sec)
    _bu=$(kv_get "$DAEMON_STATE" backoff_until)
    _nr=$(kv_get "$DAEMON_STATE" next_run)
    assert_rc "backoff stage $_stage core exit propagated" 1 "$WD_RC"
    assert_eq "backoff stage $_stage value" "$_stage" \
        "$(kv_get "$DAEMON_STATE" backoff_stage)"
    assert_eq "backoff stage $_stage delay $_exp" "$_exp" "$_delay"
    assert_eq "backoff stage $_stage backoff_until=updated+delay" \
        "$((_updated + _exp))" "$_bu"
    assert_eq "backoff stage $_stage next_run=updated+delay" \
        "$((_updated + _exp))" "$_nr"
    assert_eq "backoff stage $_stage hour_rotations incremented" "$_stage" \
        "$(kv_get "$DAEMON_STATE" hour_rotations)"
    assert_eq "backoff stage $_stage last_core_exit=1" "1" \
        "$(kv_get "$DAEMON_STATE" last_core_exit)"
    assert_eq "backoff stage $_stage last_rotation_performed=1" "1" \
        "$(kv_get "$DAEMON_STATE" last_rotation_performed)"
    assert_not_contains "backoff stage $_stage core invoked without --no-rotate" \
        "$(last_core_call)" "--no-rotate"
done

# Sixth rotation allowed by hour cap still caps stage at 5 / delay 900.
kv_set "$DAEMON_STATE" backoff_until 0
run_once
_updated=$(kv_get "$DAEMON_STATE" updated)
assert_rc "capped backoff stage still exits 1" 1 "$WD_RC"
assert_eq "backoff stage capped at 5" "5" "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "capped delay is 900" "900" "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_eq "capped backoff_until" "$((_updated + 900))" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "hour_rotations counts sixth rotation" "6" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"

# ---------------------------------------------------------------------------
# Hourly rotation cap: core must receive --no-rotate and no rotation counted
# ---------------------------------------------------------------------------
printf '\n--- scheduler hourly rotation cap ---\n'
setup_daemon_case
settings_set MAX_ROTATIONS_PER_HOUR 2
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=1
core_conf_set core_auto_suppress=1
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=2 backoff_stage=2 \
    backoff_until=0 next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0
run_once
assert_rc "hour cap disallowed rotation exits with core rc 1" 1 "$WD_RC"
assert_contains "core receives --no-rotate at hourly cap" "$(last_core_call)" \
    "argv=--no-rotate"
_updated=$(kv_get "$DAEMON_STATE" updated)
_delay=$(kv_get "$DAEMON_STATE" last_delay_sec)
_hs_after=$(kv_get "$DAEMON_STATE" hour_start)
assert_eq "hour cap delay waits for next clock hour" \
    "$((_hs_after + 3600 - _updated))" "$_delay"
assert_eq "hour cap next_run" "$((_updated + _delay))" \
    "$(kv_get "$DAEMON_STATE" next_run)"
assert_eq "hour cap does not count a rotation" "2" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "hour cap leaves backoff stage unchanged" "2" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "hour cap leaves backoff_until 0" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "hour cap last_core_exit" "1" "$(kv_get "$DAEMON_STATE" last_core_exit)"
assert_eq "hour cap last_rotation_performed 0" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"
assert_file_contains "mock core state was BACKOFF suppressed" "$STATE_FILE" \
    "rotation_suppressed=1"

# MAX_ROTATIONS_PER_HOUR=0 means never rotate.
printf '\n--- scheduler MAX_ROTATIONS_PER_HOUR=0 ---\n'
settings_set MAX_ROTATIONS_PER_HOUR 0
rm -f "$MOCK_CORE_DIR/calls.log"
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=0 backoff_stage=0 \
    backoff_until=0 next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0
run_once
assert_contains "max=0 passes --no-rotate to core" "$(last_core_call)" \
    "argv=--no-rotate"
assert_eq "max=0 does not count a rotation" "0" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "max=0 last_rotation_performed 0" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"

# ---------------------------------------------------------------------------
# Embargo (backoff_until in the future) -> --no-rotate, delay until embargo end
# ---------------------------------------------------------------------------
printf '\n--- scheduler embargo ---\n'
setup_daemon_case
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=1
core_conf_set core_auto_suppress=1
_now=$(date +%s)
_until=$((_now + 100))
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=1 backoff_stage=2 \
    backoff_until="$_until" next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0
run_once
assert_rc "embargo core rc exits 1" 1 "$WD_RC"
assert_contains "embargo passes --no-rotate" "$(last_core_call)" "argv=--no-rotate"
_updated=$(kv_get "$DAEMON_STATE" updated)
assert_eq "embargo leaves stage unchanged" "2" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "embargo does not increment hour_rotations" "1" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "embargo leaves backoff_until unchanged" "$_until" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
_delay=$(kv_get "$DAEMON_STATE" last_delay_sec)
assert_eq "embargo delay is remaining embargo" "$((_until - _updated))" \
    "$_delay"
assert_eq "embargo next_run" "$((_updated + _delay))" \
    "$(kv_get "$DAEMON_STATE" next_run)"
assert_eq "embargo last_rotation_performed 0" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"

# ---------------------------------------------------------------------------
# BACKOFF suppressed while policy allowed (rotate request failed)
# ---------------------------------------------------------------------------
printf '\n--- scheduler suppressed failure with policy allowed ---\n'
setup_daemon_case
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=0
core_conf_set core_rot_suppressed=1
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=1 backoff_stage=1 \
    backoff_until=0 next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0
run_once
assert_rc "suppressed allowed core rc exits 1" 1 "$WD_RC"
assert_not_contains "policy allowed invokes core without --no-rotate" \
    "$(last_core_call)" "--no-rotate"
_updated=$(kv_get "$DAEMON_STATE" updated)
assert_eq "suppressed allowed uses RETRY_INTERVAL_SEC" "11" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_eq "suppressed allowed next_run" "$((_updated + 11))" \
    "$(kv_get "$DAEMON_STATE" next_run)"
assert_eq "suppressed allowed leaves stage" "1" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "suppressed allowed leaves hour_rotations" "1" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "suppressed allowed leaves backoff_until 0" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "suppressed allowed last_rotation_performed 0" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"

# ---------------------------------------------------------------------------
# OK resets backoff stage/embargo and uses CHECK_INTERVAL_SEC
# ---------------------------------------------------------------------------
printf '\n--- scheduler OK resets backoff ---\n'
setup_daemon_case
core_conf_reset
core_conf_set core_exit=0
core_conf_set core_state=OK
core_conf_set core_rot_performed=0
_now=$(date +%s)
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=2 backoff_stage=3 \
    backoff_until="$((_now + 500))" next_run=0 last_delay_sec=0 \
    last_core_exit=1 last_rotation_performed=1 updated=0
run_once
assert_rc "OK core exits 0" 0 "$WD_RC"
assert_contains "OK with active embargo still calls core with --no-rotate" \
    "$(last_core_call)" "argv=--no-rotate"
_updated=$(kv_get "$DAEMON_STATE" updated)
assert_eq "OK resets backoff_stage to 0" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "OK resets backoff_until to 0" "0" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "OK delay is CHECK_INTERVAL_SEC" "123" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_eq "OK next_run" "$((_updated + 123))" \
    "$(kv_get "$DAEMON_STATE" next_run)"
assert_eq "OK last_core_exit 0" "0" "$(kv_get "$DAEMON_STATE" last_core_exit)"
assert_eq "OK last_rotation_performed 0" "0" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"
assert_eq "OK hour_rotations unchanged" "2" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"

# ---------------------------------------------------------------------------
# UPSTREAM_DOWN / LOCAL_ERROR / STARTING: no stage/hour/embargo changes
# ---------------------------------------------------------------------------
printf '\n--- scheduler non-BACKOFF states preserve rotation state ---\n'
for _spec in "UPSTREAM_DOWN 2" "LOCAL_ERROR 3" "STARTING 4"; do
    _st=${_spec%% *}
    _rc=${_spec#* }
    setup_daemon_case
    core_conf_reset
    core_conf_set core_exit="$_rc"
    core_conf_set core_state="$_st"
    core_conf_set core_rot_performed=0
    core_conf_set core_rot_suppressed=0
    _now=$(date +%s)
    _until=$((_now + 500))
    _hs=$(current_hour)
    seed_daemon_state hour_start="$_hs" hour_rotations=3 backoff_stage=2 \
        backoff_until="$_until" next_run=0 last_delay_sec=999 \
        last_core_exit=0 last_rotation_performed=1 updated=0
    run_once
    assert_rc "$_st exit code propagated" "$_rc" "$WD_RC"
    assert_eq "$_st leaves stage" "2" "$(kv_get "$DAEMON_STATE" backoff_stage)"
    assert_eq "$_st leaves hour_rotations" "3" \
        "$(kv_get "$DAEMON_STATE" hour_rotations)"
    assert_eq "$_st leaves backoff_until" "$_until" \
        "$(kv_get "$DAEMON_STATE" backoff_until)"
    _updated=$(kv_get "$DAEMON_STATE" updated)
    assert_eq "$_st delay is RETRY_INTERVAL_SEC" "11" \
        "$(kv_get "$DAEMON_STATE" last_delay_sec)"
    assert_eq "$_st next_run" "$((_updated + 11))" \
        "$(kv_get "$DAEMON_STATE" next_run)"
    assert_eq "$_st last_core_exit" "$_rc" \
        "$(kv_get "$DAEMON_STATE" last_core_exit)"
    assert_eq "$_st last_rotation_performed 0" "0" \
        "$(kv_get "$DAEMON_STATE" last_rotation_performed)"
done

# ---------------------------------------------------------------------------
# Core rc 75 (lock busy): preserve daemon state byte-for-byte (A-26)
# Out-of-range rc (e.g. 143): no post-processing of stale core state
# ---------------------------------------------------------------------------
printf '\n--- scheduler ignores stale core state on rc 75 / unexpected rc ---\n'
setup_daemon_case
core_conf_reset
core_conf_set core_exit=75
core_conf_set core_state=OK
core_conf_set core_rot_performed=1
core_conf_set core_rot_suppressed=0
_now=$(date +%s)
_until=$((_now + 500))
_hs=$(current_hour)
seed_daemon_state hour_start="$_hs" hour_rotations=3 backoff_stage=2 \
    backoff_until="$_until" next_run=0 last_delay_sec=999 \
    last_core_exit=0 last_rotation_performed=1 updated=0
cp "$DAEMON_STATE" "$ROOT/dstate.rc75"
run_once
assert_rc "core rc 75 propagated unchanged" 75 "$WD_RC"
assert_eq "rc 75 leaves daemon state untouched" \
    "$(cat "$ROOT/dstate.rc75")" "$(cat "$DAEMON_STATE")"

for _rc in 5 143; do
    setup_daemon_case
    core_conf_reset
    core_conf_set core_exit="$_rc"
    core_conf_set core_state=OK
    core_conf_set core_rot_performed=1
    core_conf_set core_rot_suppressed=0
    _now=$(date +%s)
    _until=$((_now + 500))
    _hs=$(current_hour)
    seed_daemon_state hour_start="$_hs" hour_rotations=3 backoff_stage=2 \
        backoff_until="$_until" next_run=0 last_delay_sec=999 \
        last_core_exit=0 last_rotation_performed=1 updated=0
    run_once
    assert_rc "core rc $_rc propagated unchanged" "$_rc" "$WD_RC"
    assert_eq "rc $_rc leaves stage" "2" "$(kv_get "$DAEMON_STATE" backoff_stage)"
    assert_eq "rc $_rc leaves hour_rotations" "3" \
        "$(kv_get "$DAEMON_STATE" hour_rotations)"
    assert_eq "rc $_rc leaves backoff_until" "$_until" \
        "$(kv_get "$DAEMON_STATE" backoff_until)"
    _updated=$(kv_get "$DAEMON_STATE" updated)
    assert_eq "rc $_rc delay is RETRY_INTERVAL_SEC" "11" \
        "$(kv_get "$DAEMON_STATE" last_delay_sec)"
    assert_eq "rc $_rc next_run" "$((_updated + 11))" \
        "$(kv_get "$DAEMON_STATE" next_run)"
    assert_eq "rc $_rc last_core_exit" "$_rc" \
        "$(kv_get "$DAEMON_STATE" last_core_exit)"
    assert_eq "rc $_rc last_rotation_performed 0" "0" \
        "$(kv_get "$DAEMON_STATE" last_rotation_performed)"
done

# ---------------------------------------------------------------------------
# Disabled --once: exit 1, no core call, daemon state untouched
# ---------------------------------------------------------------------------
printf '\n--- watchdogd --once when disabled ---\n'
setup_daemon_case
settings_set WATCHDOG_ENABLED 0
seed_daemon_state hour_start=123 hour_rotations=2 backoff_stage=1 \
    backoff_until=456 next_run=789 last_delay_sec=60 last_core_exit=1 \
    last_rotation_performed=1 updated=100
cp "$DAEMON_STATE" "$ROOT/dstate.before"
rm -f "$MOCK_CORE_DIR/calls.log"
run_once
assert_rc "disabled --once exits 1" 1 "$WD_RC"
assert_file_contains "disabled --once prints disabled message" "$ROOT/out" "disabled"
assert_eq "disabled --once makes no core call" "0" "$(core_calls)"
assert_eq "disabled --once leaves daemon state untouched" \
    "$(cat "$ROOT/dstate.before")" "$(cat "$DAEMON_STATE")"

# ---------------------------------------------------------------------------
# Hour rollover resets hour_rotations and allows rotation again
# ---------------------------------------------------------------------------
printf '\n--- scheduler hour rollover ---\n'
setup_daemon_case
settings_set MAX_ROTATIONS_PER_HOUR 2
settings_set CHECK_INTERVAL_SEC 123
core_conf_reset
core_conf_set core_exit=1
core_conf_set core_state=BACKOFF
core_conf_set core_rot_performed=1
core_conf_set core_auto_suppress=1
_now=$(date +%s)
_hs=$((_now - _now % 3600))
_old=$((_hs - 7200))
seed_daemon_state hour_start="$_old" hour_rotations=5 backoff_stage=0 \
    backoff_until=0 next_run=0 last_delay_sec=0 last_core_exit=0 \
    last_rotation_performed=0 updated=0
run_once
assert_rc "hour rollover core rc exits 1" 1 "$WD_RC"
assert_not_contains "hour rollover resets cap and allows core rotation" \
    "$(last_core_call)" "--no-rotate"
_after_hs=$(kv_get "$DAEMON_STATE" hour_start)
_now_hs=$(current_hour)
_updated=$(kv_get "$DAEMON_STATE" updated)
assert_eq "hour rollover hour_start is current hour" "$_now_hs" "$_after_hs"
assert_eq "hour rollover resets hour_rotations then counts one" "1" \
    "$(kv_get "$DAEMON_STATE" hour_rotations)"
assert_eq "hour rollover stage increments to 1" "1" \
    "$(kv_get "$DAEMON_STATE" backoff_stage)"
assert_eq "hour rollover backoff delay 60" "60" \
    "$(kv_get "$DAEMON_STATE" last_delay_sec)"
assert_eq "hour rollover backoff_until" "$((_updated + 60))" \
    "$(kv_get "$DAEMON_STATE" backoff_until)"
assert_eq "hour rollover last_core_exit 1" "1" \
    "$(kv_get "$DAEMON_STATE" last_core_exit)"
assert_eq "hour rollover last_rotation_performed 1" "1" \
    "$(kv_get "$DAEMON_STATE" last_rotation_performed)"

# ---------------------------------------------------------------------------
# Long-running daemon: stale lock recovery, initial grace, duplicate daemon,
# SIGTERM during core wait forwards TERM and cleans up
# ---------------------------------------------------------------------------
printf '\n--- watchdogd daemon loop: stale lock, initial grace, lock, signals ---\n'
setup_daemon_case
settings_set STARTUP_GRACE_SEC 1
settings_set CHECK_INTERVAL_SEC 1
settings_set RETRY_INTERVAL_SEC 1
settings_set MAX_ROTATIONS_PER_HOUR 10
core_conf_reset
sh -c 'exit 0' &
_dead_pid=$!
wait "$_dead_pid" 2>/dev/null || true
mkdir -p "$RUN_DIR/watchdog.lock"
printf '%s\n' "$_dead_pid" > "$RUN_DIR/watchdog.lock/pid"
printf '%s\n' "$_dead_pid" > "$RUN_DIR/watchdogd.pid"
"$WATCHDOGD_BIN" </dev/null > "$ROOT/daemon.out" 2>&1 &
daemon_pid=$!
track_pid "$daemon_pid"
if wait_for_file "$RUN_DIR/watchdogd.pid" 50; then
    wait_for_file "$DAEMON_STATE" 50 || true
    _wd_pid=$(cat "$RUN_DIR/watchdogd.pid")
    assert_eq "daemon pidfile contains own PID" "$daemon_pid" "$_wd_pid"
    assert_eq "stale lock replaced with own PID" "$daemon_pid" \
        "$(cat "$RUN_DIR/watchdog.lock/pid")"
    _updated=$(kv_get "$DAEMON_STATE" updated)
    assert_eq "initial grace last_delay_sec is STARTUP_GRACE_SEC" "1" \
        "$(kv_get "$DAEMON_STATE" last_delay_sec)"
    assert_eq "initial grace next_run=updated+grace" "$((_updated + 1))" \
        "$(kv_get "$DAEMON_STATE" next_run)"
    assert_eq "no core call before initial grace elapses" "0" "$(core_calls)"
    if wait_for_pattern "$MOCK_CORE_DIR/calls.log" "argc=" 80; then
        pass "core called after initial grace"
    else
        fail "core called after initial grace"
    fi
    assert_file_contains "daemon invokes core without --no-rotate when allowed" \
        "$MOCK_CORE_DIR/calls.log" "argc=0 argv="
    assert_file_not_contains "daemon does not pass --no-rotate when allowed" \
        "$MOCK_CORE_DIR/calls.log" "--no-rotate"

    # Second long-running instance must print already running and exit 0.
    "$WATCHDOGD_BIN" > "$ROOT/dup.out" 2>&1
    _dup_rc=$?
    assert_rc "duplicate watchdogd exits 0" 0 "$_dup_rc"
    assert_file_contains "duplicate watchdogd reports already running" \
        "$ROOT/dup.out" "already running"
    assert_eq "duplicate watchdogd leaves pidfile unchanged" "$daemon_pid" \
        "$(cat "$RUN_DIR/watchdogd.pid")"
    if test_pid_alive "$daemon_pid"; then
        pass "original daemon still alive after duplicate attempt"
    else
        fail "original daemon still alive after duplicate attempt"
    fi

    # Switch mock core to blocking wait mode and wait until it is running.
    core_conf_set core_mode=wait
    if wait_for_file "$MOCK_CORE_DIR/started.marker" 120; then
        pass "daemon started blocking core child"
        _calls_before=$(core_calls)
        kill -TERM "$daemon_pid" 2>/dev/null || true
        if wait_pid_gone "$daemon_pid" 80; then
            pass "daemon exits promptly on SIGTERM during core wait"
        else
            fail "daemon exits promptly on SIGTERM during core wait"
        fi
        assert_file_exists "SIGTERM forwarded to core child" \
            "$MOCK_CORE_DIR/terminated.marker"
        assert_file_absent "daemon pidfile removed on exit" "$RUN_DIR/watchdogd.pid"
        assert_file_absent "daemon lock removed on exit" "$RUN_DIR/watchdog.lock"
        assert_eq "no new core call after SIGTERM" "$_calls_before" "$(core_calls)"
    else
        fail "daemon started blocking core child (started marker missing)"
        kill -TERM "$daemon_pid" 2>/dev/null || true
        wait_pid_gone "$daemon_pid" 50 || true
    fi
    wait "$daemon_pid" 2>/dev/null || true
else
    fail "daemon wrote watchdogd.pid"
    kill -TERM "$daemon_pid" 2>/dev/null || true
    wait_pid_gone "$daemon_pid" 50 || true
fi

printf '\n--- watchdogd SIGTERM during initial grace ---\n'
setup_daemon_case
settings_set STARTUP_GRACE_SEC 60
core_conf_reset
"$WATCHDOGD_BIN" </dev/null > "$ROOT/daemon.out" 2>&1 &
daemon_pid=$!
track_pid "$daemon_pid"
if wait_for_file "$DAEMON_STATE" 50; then
    pass "daemon wrote initial daemon state before grace"
    assert_eq "no core call during initial grace" "0" "$(core_calls)"
    kill -TERM "$daemon_pid" 2>/dev/null || true
    if wait_pid_gone "$daemon_pid" 50; then
        pass "daemon exits promptly on SIGTERM during initial grace"
    else
        fail "daemon exits promptly on SIGTERM during initial grace"
    fi
    assert_eq "no core call after early SIGTERM" "0" "$(core_calls)"
    assert_file_absent "pidfile removed after grace SIGTERM" "$RUN_DIR/watchdogd.pid"
    assert_file_absent "lock removed after grace SIGTERM" "$RUN_DIR/watchdog.lock"
    wait "$daemon_pid" 2>/dev/null || true
else
    fail "daemon wrote initial daemon state before grace"
    kill -TERM "$daemon_pid" 2>/dev/null || true
    wait_pid_gone "$daemon_pid" 50 || true
fi

finish_tests
