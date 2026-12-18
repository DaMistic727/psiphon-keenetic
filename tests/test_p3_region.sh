#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (Phase 3): psiphon region — invalid argument rc2 unchanged; lowercase
# and uppercase normalized and stored quoted while service stopped (no restart,
# no network); with live supervisor, rotate.request + USR1 + new generation,
# client replacement, datastore wipe, settings/config update, watchdog/supervisor
# stay up.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

combined_output() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null
}

grep_i() {
    grep -i -E -q -e "$1" 2>/dev/null
}

assert_region_invalid() {
    _ari_desc=$1
    shift
    _ari_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
    _ari_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
    p3_run_cli region "$@"
    assert_rc "$_ari_desc: rc 2" 2 "$WD_RC"
    assert_files_equal "$_ari_desc: settings bytes unchanged" \
        "$ROOT/region.settings.base" "$P3_SETTINGS"
    assert_path_gone "$_ari_desc: no rotate.request created" \
        "$P3_RUN_DIR/rotate.request"
    assert_eq "$_ari_desc: supervisor PID unchanged" "$_ari_sup" \
        "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
    assert_eq "$_ari_desc: client PID unchanged" "$_ari_cli" \
        "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"
}

assert_region_stored() {
    _ars_desc=$1
    _ars_output_needle=$2
    _ars_value=$3
    assert_file_contains "$_ars_desc: stores quoted EGRESS_REGION" \
        "$P3_SETTINGS" "EGRESS_REGION=\"${_ars_value}\""
    assert_eq "$_ars_desc: exactly one EGRESS_REGION line" "1" \
        "$(count_in_file "$P3_SETTINGS" "EGRESS_REGION=")"
    if [ -n "$_ars_output_needle" ]; then
        if printf '%s\n' "$(cat "$ROOT/out" "$ROOT/err")" | grep -F -q -e "$_ars_output_needle"; then
            pass "$_ars_desc: output reports resulting region"
        else
            fail "$_ars_desc: output reports resulting region"
        fi
    fi
    assert_file_contains "$_ars_desc: preserves settings sentinel comment" \
        "$P3_SETTINGS" "# region sentinel comment"
    assert_file_contains "$_ars_desc: preserves unrelated settings line" \
        "$P3_SETTINGS" "OTHER_VAR=keepme"
    assert_file_mode "$_ars_desc: settings mode 600" "$P3_SETTINGS" "-rw-------"
}

start_service_for_region() {
    PSIPHON_ROOT="$ROOT" "$TEST_SHELL_BIN" "$P3_INIT" start >/dev/null 2>&1 || true
    wait_for_file "$P3_RUN_DIR/supervisor.pid" 100 || true
    wait_for_file "$P3_RUN_DIR/client.pid" 100 || true
    wait_for_pattern "$P3_RUN_DIR/supervisor.state" "state=running" 100 || true
}

# ---------------------------------------------------------------------------
# Setup installed root, service running, custom settings comment/key
# ---------------------------------------------------------------------------
printf '\n--- setup v0.1.0 installed with running service ---\n'
p3_reset_installed_root
assert_rc "baseline install for region exits 0" 0 "$WD_RC"
printf '# region sentinel comment\n' >> "$P3_SETTINGS"
printf 'OTHER_VAR=keepme\n' >> "$P3_SETTINGS"
chmod 600 "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/region.settings.base"
assert_service_running "region baseline"

# ---------------------------------------------------------------------------
# 1. Invalid arguments rc 2 leave settings/service untouched
# ---------------------------------------------------------------------------
printf '\n--- region invalid arguments ---\n'
p3_clear_mock_logs
assert_region_invalid "region missing argument"
assert_region_invalid "region three letters" DEU
assert_region_invalid "region digit" D1
assert_region_invalid "region numeric" 12
assert_region_invalid "region extra argument" DE extra
assert_eq "region invalid arguments make no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

# ---------------------------------------------------------------------------
# 2. Service stopped: normalized/quoted save only, no rotation/restart/network
# ---------------------------------------------------------------------------
printf '\n--- region saved while service stopped ---\n'
_old_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_old_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_old_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
p3_stop_service
[ -z "$_old_sup" ] || wait_pid_gone "$_old_sup" 80 || true
[ -z "$_old_cli" ] || wait_pid_gone "$_old_cli" 80 || true
[ -z "$_old_wd" ] || wait_pid_gone "$_old_wd" 80 || true
assert_service_stopped "region stopped baseline"

p3_clear_mock_logs
p3_run_cli region de
assert_rc "region de while stopped exits 0" 0 "$WD_RC"
assert_region_stored "region de" "DE" "DE"
assert_service_stopped "after region de"
assert_path_gone "region de stopped creates no rotate.request" \
    "$P3_RUN_DIR/rotate.request"
assert_eq "region de while stopped makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

p3_run_cli region US
assert_rc "region US while stopped exits 0" 0 "$WD_RC"
assert_region_stored "region US" "US" "US"
assert_service_stopped "after region US"

p3_run_cli region auto
assert_rc "region auto while stopped exits 0" 0 "$WD_RC"
assert_region_stored "region auto" "" ""

p3_run_cli region fr
assert_rc "region fr while stopped exits 0" 0 "$WD_RC"
assert_region_stored "region fr" "FR" "FR"

p3_run_cli region ""
assert_rc "region empty argument while stopped exits 0" 0 "$WD_RC"
assert_region_stored "region empty" "" ""

# ---------------------------------------------------------------------------
# 3. Live supervisor: rotate.request + USR1, new generation/client, data wipe
# ---------------------------------------------------------------------------
printf '\n--- region with live supervisor rotates via rotate protocol ---\n'
start_service_for_region
assert_service_running "region live service"
_live_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_live_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_live_wd=$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")
_live_gen=$(cat "$P3_RUN_DIR/generation" 2>/dev/null || true)
if [ -z "$_live_gen" ]; then
    _live_gen=0
fi
printf 'datastore-wipe-sentinel\n' > "$P3_DATA_DIR/wipe-sentinel.txt"
assert_file_exists "region live: datastore sentinel created" \
    "$P3_DATA_DIR/wipe-sentinel.txt"

p3_clear_mock_logs
p3_run_cli region br
assert_rc "region br with live service exits 0" 0 "$WD_RC"
_out=$(cat "$ROOT/out")
if printf '%s\n' "$_out" | grep -F -q "BR"; then
    pass "region br output reports resulting region"
else
    fail "region br output reports resulting region"
fi
assert_file_contains "region br stores quoted EGRESS_REGION" \
    "$P3_SETTINGS" 'EGRESS_REGION="BR"'
assert_eq "region br writes one EGRESS_REGION line" "1" \
    "$(count_in_file "$P3_SETTINGS" "EGRESS_REGION=")"
assert_file_mode "region br keeps settings mode 600" "$P3_SETTINGS" "-rw-------"
assert_file_contains "region br preserves settings sentinel comment" \
    "$P3_SETTINGS" "# region sentinel comment"
assert_file_contains "region br preserves unrelated line" \
    "$P3_SETTINGS" "OTHER_VAR=keepme"

_new_sup=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_new_cli=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")
_new_gen=$(cat "$P3_RUN_DIR/generation" 2>/dev/null || true)
if [ -n "$_new_gen" ] && [ "$_new_gen" -gt "$_live_gen" ] 2>/dev/null; then
    pass "region rotation advanced generation ($_live_gen -> $_new_gen)"
else
    fail "region rotation advanced generation ($_live_gen -> $_new_gen)"
fi
assert_eq "region rotation keeps supervisor running (same PID)" \
    "$_live_sup" "$_new_sup"
if test_pid_alive "$_new_sup"; then
    pass "region rotation: supervisor alive after rotation"
else
    fail "region rotation: supervisor alive after rotation"
fi
assert_ne "region rotation replaced client PID" "$_live_cli" "$_new_cli"
if test_pid_alive "$_new_cli"; then
    pass "region rotation: new client alive"
else
    fail "region rotation: new client alive"
fi
if wait_pid_gone "$_live_cli" 80; then
    pass "region rotation: old client stopped"
else
    fail "region rotation: old client stopped"
fi
assert_path_gone "region rotation consumed rotate.request" \
    "$P3_RUN_DIR/rotate.request"
assert_path_gone "region rotation wiped datastore sentinel" \
    "$P3_DATA_DIR/wipe-sentinel.txt"
assert_file_mode "region rotation keeps datastore dir mode 700" "$P3_DATA_DIR" "drwx------"
assert_file_contains "region rotation rendered new config EgressRegion" \
    "$P3_CONFIG" '"EgressRegion": "BR"'
assert_eq "region rotation keeps watchdogd PID (watchdog stays up)" \
    "$_live_wd" "$(p3_pid_from_file "$P3_RUN_DIR/watchdogd.pid")"
if [ -n "$_live_wd" ] && test_pid_alive "$_live_wd"; then
    pass "region rotation: watchdogd still alive"
else
    fail "region rotation: watchdogd still alive"
fi
assert_service_running "region live post-rotation"
assert_eq "region rotation makes no curl calls" "0" \
    "$(count_in_file "$P3_MOCKCONF/curl.log" "url=")"

finish_tests
