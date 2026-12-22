#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2034  # p3 globals
# Coverage (v0.2.0 integration): autostart setting survives updates/rollbacks
# together with the previous service running state; update --check --json and
# version --json contracts; installed versioned layout includes lib modules;
# real-backend TUI smoke through a PTY (no mock backend).

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

json_field() {
    python3 -c '
import json, sys
d = json.load(sys.stdin)
cur = d
for key in sys.argv[1].split("."):
    cur = cur[key]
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

printf '\n--- update/rollback preserve autostart=0 and running state ---\n'
p3_reset_installed_root
p3_run_cli autostart off
assert_rc "autostart off exits 0" 0 "$WD_RC"
assert_service_running "disabling autostart leaves running service untouched"
assert_eq "autostart setting persists 0" "0" "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"
p3_make_release 0.2.0 working
p3_clear_mock_logs
p3_run_cli update --version 0.2.0
assert_rc "update to 0.2.0 with autostart=0 exits 0" 0 "$WD_RC"
p3_assert_current_version "update to 0.2.0" 0.2.0
assert_service_running "update restarts running service despite autostart=0"
assert_eq "update preserves AUTOSTART_ENABLED=0" "0" "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"
p3_run_cli rollback
assert_rc "rollback to 0.1.0 with autostart=0 exits 0" 0 "$WD_RC"
p3_assert_current_version "rollback to 0.1.0" 0.1.0
assert_service_running "rollback restarts running service"
assert_eq "rollback preserves AUTOSTART_ENABLED=0" "0" "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"

p3_stop_service
assert_service_stopped "stopped before update"
p3_run_cli update --version 0.2.0
assert_rc "stopped update with autostart=0 exits 0" 0 "$WD_RC"
p3_assert_current_version "stopped update to 0.2.0" 0.2.0
assert_service_stopped "stopped update remains stopped"
assert_eq "stopped update preserves AUTOSTART_ENABLED=0" "0" "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"
p3_run_cli rollback
assert_rc "stopped rollback with autostart=0 exits 0" 0 "$WD_RC"
p3_assert_current_version "stopped rollback to 0.1.0" 0.1.0
assert_service_stopped "stopped rollback remains stopped"
assert_eq "stopped rollback preserves AUTOSTART_ENABLED=0" "0" "$(kv_get "$P3_SETTINGS" AUTOSTART_ENABLED)"

printf '\n--- v0.1.3 -> v0.2.0 update and rollback ---\n'
p3_root_new
p3_make_release 0.1.3 working
p3_set_latest 0.1.3
p3_run_install --version 0.1.3
assert_rc "fresh v0.1.3 install exits 0" 0 "$WD_RC"
p3_assert_current_version "fresh v0.1.3 install" 0.1.3
assert_service_running "fresh v0.1.3 install"
p3_run_cli config set DENY_REGIONS ""
assert_rc "clear DENY_REGIONS before upgrade" 0 "$WD_RC"
p3_make_release 0.2.0 working
p3_set_latest 0.2.0
p3_run_cli update --version 0.2.0
assert_rc "update v0.1.3 -> v0.2.0 exits 0" 0 "$WD_RC"
p3_assert_current_version "update v0.1.3 -> v0.2.0" 0.2.0
assert_service_running "update v0.1.3 -> v0.2.0"
p3_run_cli version --json
assert_eq "v0.2.0 version json project after upgrade" "0.2.0" "$(json_field project)"
assert_eq "v0.2.0 version json previous after upgrade" "0.1.3" "$(json_field previous)"
assert_eq "v0.2.0 rollback available after upgrade" "true" "$(json_field rollback_available)"
assert_eq "empty DENY_REGIONS preserved after update" "" "$(kv_get "$P3_SETTINGS" DENY_REGIONS)"
p3_run_cli status --kv
assert_contains "status --kv previous v0.1.3" "$(cat "$ROOT/out")" "version.previous=0.1.3"
assert_contains "status --kv config valid after update" "$(cat "$ROOT/out")" "config.valid=1"
p3_run_cli rollback
assert_rc "rollback v0.2.0 -> v0.1.3 exits 0" 0 "$WD_RC"
p3_assert_current_version "rollback v0.2.0 -> v0.1.3" 0.1.3
assert_service_running "rollback v0.2.0 -> v0.1.3"
assert_eq "empty DENY_REGIONS preserved after rollback" "" "$(kv_get "$P3_SETTINGS" DENY_REGIONS)"

printf '\n--- update --check --json / version --json ---\n'
p3_reset_installed_root
p3_make_release 0.2.0 working
p3_make_release 0.3.0 working
p3_set_latest 0.3.0
p3_run_cli update --check --json
assert_rc "update --check --json exits 0" 0 "$WD_RC"
assert_eq "update check json installed" "0.1.0" "$(json_field installed)"
assert_eq "update check json available" "0.3.0" "$(json_field available)"
assert_eq "update check json update_available" "true" "$(json_field update_available)"
p3_run_cli version --json
assert_rc "version --json exits 0" 0 "$WD_RC"
assert_eq "version json project" "0.1.0" "$(json_field project)"
assert_eq "version json installed" "0.1.0" "$(json_field installed)"
assert_eq "version json no previous" "null" "$(json_field previous)"
assert_eq "version json rollback false" "false" "$(json_field rollback_available)"
p3_run_install --update --version 0.2.0
assert_rc "install update to 0.2.0 exits 0" 0 "$WD_RC"
p3_run_cli version --json
assert_eq "version json previous after update" "0.1.0" "$(json_field previous)"
assert_eq "version json rollback true after update" "true" "$(json_field rollback_available)"
p3_run_cli status --kv
assert_contains "installed status --kv project version" "$(cat "$ROOT/out")" "version.project=0.2.0"
assert_contains "installed status --kv previous version" "$(cat "$ROOT/out")" "version.previous=0.1.0"
assert_contains "installed status --kv rollback available" "$(cat "$ROOT/out")" "version.rollback_available=1"
p3_assert_active_layout "lib modules packaged" 0.2.0
assert_file_exists "active version has ui module" "$P3_LIB_DIR/0.2.0/lib/ui.sh"

printf '\n--- real-backend TUI smoke via PTY ---\n'
if command -v python3 >/dev/null 2>&1; then
    p3_root_new
    p3_make_release 0.2.0 working
    p3_set_latest 0.2.0
    p3_run_install --version 0.2.0
    _script="$ROOT/tui.script"
    _raw="$ROOT/tui.raw"
    _clean="$ROOT/tui.clean"
    cat > "$_script" <<'EOF'
wait Select action 5
sendline 2
wait Export configuration 3
sendline b
sleep 0.3
sendline 0
expect-exit
EOF
    env PSIPHON_ROOT="$ROOT" TERM=xterm COLUMNS=80 \
        python3 "$TESTS_DIR/tui_pty_drive.py" --cols 80 --rows 24 \
        --script "$_script" --out "$_raw" --timeout 20 -- \
        "$TEST_SHELL_BIN" "$P3_CLI" menu
    _tui_rc=$?
    assert_eq "real-backend TUI exits 0" "0" "$_tui_rc"
    python3 "$TESTS_DIR/tui_normalize.py" "$_raw" "$_clean"
    assert_file_contains "real-backend TUI main rendered" "$_clean" "Select action:"
    assert_file_contains "real-backend TUI settings rendered" "$_clean" "Export configuration"
    assert_file_contains "real-backend TUI status from backend" "$_clean" "Connection"
    p3_stop_service
else
    printf 'SKIP: python3 not available; real-backend PTY smoke skipped\n'
fi

finish_tests
