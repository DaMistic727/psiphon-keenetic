#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P2-1 Multi-instance):
# - Default instance backward compatibility (paths, commands, JSON instance="default")
# - psiphon instance create / list / status / delete (name validation, port conflict checks)
# - Full runtime isolation between default and named instances (config, datastore, PID,
#   generation, watchdog, logs, rotate, region, pool)
# - Independent start/stop/restart of one instance never disturbs another running instance
# - S99psiphon without PSIPHON_INSTANCE starts/stops all enabled instances
# - Transactional update & rollback across multiple running instances

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

# ---------------------------------------------------------------------------
# 1. Default instance backward compatibility + instance create/list/delete
# ---------------------------------------------------------------------------
printf '\n--- multi-instance CLI: create, validation, port conflicts, list ---\n'
p3_root_new
p3_make_release 0.4.0 working
p3_set_latest 0.4.0
p3_run_install --version 0.4.0
assert_rc "baseline default install exits 0" 0 "$WD_RC"

# Default status --json emits additive "instance": "default"
p3_run_cli status --json
assert_rc "default status --json exits 0" 0 "$WD_RC"
assert_file_contains "default status --json includes instance=default" "$ROOT/out" '"instance": "default"'

p3_run_cli status --kv
assert_rc "default status --kv exits 0" 0 "$WD_RC"
assert_file_contains "default status --kv includes instance=default" "$ROOT/out" "instance=default"

# Invalid names rejected
p3_run_cli instance create default --socks-port 10820
assert_rc "instance create rejects reserved name default" 2 "$WD_RC"
p3_run_cli instance create all --socks-port 10820
assert_rc "instance create rejects reserved name all" 2 "$WD_RC"
p3_run_cli instance create ../evil --socks-port 10820
assert_rc "instance create rejects path traversal name" 2 "$WD_RC"
p3_run_cli instance create -bad --socks-port 10820
assert_rc "instance create rejects leading dash name" 2 "$WD_RC"

# Port conflict with default (SOCKS_PORT=10810) rejected!
p3_run_cli instance create ai --socks-port 10810
assert_ne "instance create rejects SOCKS port colliding with default" "0" "$WD_RC"
assert_file_absent "conflicting instance settings not created" "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf"

# Create valid named instance 'ai'
p3_run_cli instance create ai --socks-port 10820 --region DE,NL --profile ai --gomemlimit 48MiB
assert_rc "instance create ai exits 0" 0 "$WD_RC"
assert_file_exists "ai settings.conf created" "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf"
assert_file_exists "ai data dir created" "$P3_PREFIX/var/lib/psiphon/instances/ai/data"
assert_eq "ai SOCKS_PORT=10820" "10820" "$(kv_get "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf" SOCKS_PORT)"
assert_eq "ai WATCHDOG_PROFILE=ai" "ai" "$(kv_get "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf" WATCHDOG_PROFILE)"
assert_eq "ai REGION_POOL=DE NL" '"DE NL"' "$(kv_get "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf" REGION_POOL)"
assert_eq "ai GOMEMLIMIT=48MiB" '"48MiB"' "$(kv_get "$P3_PREFIX/etc/psiphon/instances/ai/settings.conf" GOMEMLIMIT)"

# Duplicate instance name or port conflict with 'ai' rejected
p3_run_cli instance create ai --socks-port 10821
assert_ne "duplicate instance name rejected" "0" "$WD_RC"
p3_run_cli instance create media --socks-port 10820
assert_ne "instance create rejects port colliding with existing named instance" "0" "$WD_RC"

# Create second named instance 'media' with HTTP enabled
p3_run_cli instance create media --socks-port 10830 --http-port 8083 --region US --autostart 0
assert_rc "instance create media exits 0" 0 "$WD_RC"
assert_eq "media HTTP_ENABLED=1" "1" "$(kv_get "$P3_PREFIX/etc/psiphon/instances/media/settings.conf" HTTP_ENABLED)"
assert_eq "media HTTP_PORT=8083" "8083" "$(kv_get "$P3_PREFIX/etc/psiphon/instances/media/settings.conf" HTTP_PORT)"
assert_eq "media AUTOSTART_ENABLED=0" "0" "$(kv_get "$P3_PREFIX/etc/psiphon/instances/media/settings.conf" AUTOSTART_ENABLED)"

# List instances (plain and JSON)
p3_run_cli instance list
assert_rc "instance list exits 0" 0 "$WD_RC"
assert_file_contains "instance list shows default" "$ROOT/out" "default"
assert_file_contains "instance list shows ai" "$ROOT/out" "ai"
assert_file_contains "instance list shows media" "$ROOT/out" "media"

p3_run_cli instance list --json
assert_rc "instance list --json exits 0" 0 "$WD_RC"
if python3 - "$ROOT/out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
names = {item["name"]: item for item in d["instances"]}
assert "default" in names and "ai" in names and "media" in names, names
assert names["default"]["socks_port"] == 10810
assert names["ai"]["socks_port"] == 10820
assert names["media"]["socks_port"] == 10830
PY
then
    pass "instance list --json returns valid JSON with all instances"
else
    fail "instance list --json invalid: $(cat "$ROOT/out")"
fi

# ---------------------------------------------------------------------------
# 2. Full runtime isolation between default and named instance 'ai'
# ---------------------------------------------------------------------------
printf '\n--- runtime isolation: start/stop/rotate/region/config independently ---\n'
_def_sup_before=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_def_cli_before=$(p3_pid_from_file "$P3_RUN_DIR/client.pid")

p3_run_cli -i ai start
assert_rc "psiphon -i ai start exits 0" 0 "$WD_RC"
_ai_run="$ROOT/tmp/psiphon/instances/ai/run"
_ai_sup=$(p3_pid_from_file "$_ai_run/supervisor.pid")
_ai_cli=$(p3_pid_from_file "$_ai_run/client.pid")
assert_ne "ai supervisor PID differs from default" "$_def_sup_before" "$_ai_sup"
assert_ne "ai client PID differs from default" "$_def_cli_before" "$_ai_cli"
if test_pid_alive "$_ai_sup" && test_pid_alive "$_ai_cli"; then
    pass "ai supervisor and client are alive"
else
    fail "ai supervisor/client not alive (sup=$_ai_sup cli=$_ai_cli)"
fi
assert_file_exists "ai generated psiphon.config in isolated dir" \
    "$P3_PREFIX/etc/psiphon/instances/ai/psiphon.config"
assert_file_contains "ai psiphon.config uses SOCKS port 10820" \
    "$P3_PREFIX/etc/psiphon/instances/ai/psiphon.config" '"LocalSocksProxyPort": 10820'
assert_file_contains "default psiphon.config still uses SOCKS port 10810" \
    "$P3_PREFIX/etc/psiphon/psiphon.config" '"LocalSocksProxyPort": 10810'

# Default processes completely undisturbed by starting ai
assert_eq "default supervisor PID unchanged after ai start" "$_def_sup_before" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "default client PID unchanged after ai start" "$_def_cli_before" \
    "$(p3_pid_from_file "$P3_RUN_DIR/client.pid")"

# Status for ai reports instance="ai" and port 10820
p3_run_cli -i ai status --json
assert_rc "psiphon -i ai status --json exits 0" 0 "$WD_RC"
assert_file_contains "ai status --json has instance=ai" "$ROOT/out" '"instance": "ai"'
assert_file_contains "ai status --json has port 10820" "$ROOT/out" '"port": 10820'

# Rotate ai -> ai generation advances, default generation & PIDs stay untouched
_def_gen_before=$(cat "$P3_RUN_DIR/generation" 2>/dev/null || echo "")
_ai_gen_before=$(cat "$_ai_run/generation" 2>/dev/null || echo "")
p3_run_cli -i ai rotate
assert_rc "psiphon -i ai rotate exits 0" 0 "$WD_RC"
sleep 2
assert_eq "default supervisor PID untouched by ai rotate" "$_def_sup_before" \
    "$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")"
assert_eq "default generation untouched by ai rotate" "$_def_gen_before" \
    "$(cat "$P3_RUN_DIR/generation" 2>/dev/null || echo "")"
assert_ne "ai generation advanced after ai rotate" "$_ai_gen_before" \
    "$(cat "$_ai_run/generation" 2>/dev/null || echo "")"

# Stop ai -> ai stops cleanly, default stays running!
p3_run_cli -i ai stop
assert_rc "psiphon -i ai stop exits 0" 0 "$WD_RC"
if test_pid_alive "$_ai_sup"; then
    fail "ai supervisor still alive after ai stop"
else
    pass "ai supervisor stopped"
fi
if test_pid_alive "$_def_sup_before" && test_pid_alive "$_def_cli_before"; then
    pass "default supervisor and client remain alive after ai stop"
else
    fail "default was disrupted by ai stop"
fi

# ---------------------------------------------------------------------------
# 3. Transactional update & rollback across multiple running instances
# ---------------------------------------------------------------------------
printf '\n--- transactional update & rollback with default + ai running ---\n'
p3_run_cli -i ai start
assert_rc "restart ai before update exits 0" 0 "$WD_RC"
_ai_sup_pre=$(p3_pid_from_file "$_ai_run/supervisor.pid")
_def_sup_pre=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")

p3_make_release 0.4.1 working
p3_set_latest 0.4.1
p3_run_install --update --version 0.4.1
assert_rc "update 0.4.0 -> 0.4.1 with 2 running instances exits 0" 0 "$WD_RC"
assert_eq "current version is 0.4.1" "0.4.1" "$(cat "$P3_CURRENT_FILE")"
_def_sup_post=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_ai_sup_post=$(p3_pid_from_file "$_ai_run/supervisor.pid")
assert_ne "default restarted during update" "$_def_sup_pre" "$_def_sup_post"
assert_ne "ai restarted during update" "$_ai_sup_pre" "$_ai_sup_post"
if test_pid_alive "$_def_sup_post" && test_pid_alive "$_ai_sup_post"; then
    pass "both default and ai are running after update"
else
    fail "not both instances running after update (def=$_def_sup_post ai=$_ai_sup_post)"
fi

# Rollback 0.4.1 -> 0.4.0 restores both running instances
p3_run_cli rollback
assert_rc "rollback 0.4.1 -> 0.4.0 with 2 running instances exits 0" 0 "$WD_RC"
assert_eq "current version rolled back to 0.4.0" "0.4.0" "$(cat "$P3_CURRENT_FILE")"
_def_sup_rb=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_ai_sup_rb=$(p3_pid_from_file "$_ai_run/supervisor.pid")
if test_pid_alive "$_def_sup_rb" && test_pid_alive "$_ai_sup_rb"; then
    pass "both default and ai are running after rollback"
else
    fail "not both instances running after rollback (def=$_def_sup_rb ai=$_ai_sup_rb)"
fi

# ---------------------------------------------------------------------------
# 4. S99psiphon global stop/start (no PSIPHON_INSTANCE) and instance delete
# ---------------------------------------------------------------------------
printf '\n--- S99psiphon global stop/start manages all instances ---\n'
PSIPHON_ROOT="$ROOT" "$P3_PREFIX/etc/init.d/S99psiphon" stop > "$ROOT/init_stop.out" 2> "$ROOT/init_stop.err"
assert_rc "global S99psiphon stop exits 0" 0 "$?"
if test_pid_alive "$_def_sup_rb" || test_pid_alive "$_ai_sup_rb"; then
    fail "global S99psiphon stop stopped both default and ai"
else
    pass "global S99psiphon stop stopped both default and ai"
fi
PSIPHON_ROOT="$ROOT" PSIPHON_MANUAL_START=1 "$P3_PREFIX/etc/init.d/S99psiphon" start > "$ROOT/init_start.out" 2> "$ROOT/init_start.err"
assert_rc "global S99psiphon start exits 0" 0 "$?"
_def_sup_rb=$(p3_pid_from_file "$P3_RUN_DIR/supervisor.pid")
_ai_sup_rb=$(p3_pid_from_file "$_ai_run/supervisor.pid")
if test_pid_alive "$_def_sup_rb" && test_pid_alive "$_ai_sup_rb"; then
    pass "global S99psiphon start started both default and ai"
else
    fail "global S99psiphon start did not start both (def=$_def_sup_rb ai=$_ai_sup_rb)"
fi

printf '\n--- instance delete leaves default intact ---\n'
p3_run_cli instance delete default --yes
assert_rc "instance delete refuses default" 2 "$WD_RC"

p3_run_cli instance delete ai --yes
assert_rc "instance delete ai --yes exits 0" 0 "$WD_RC"
assert_file_absent "ai settings dir removed" "$P3_PREFIX/etc/psiphon/instances/ai"
assert_file_absent "ai data dir removed" "$P3_PREFIX/var/lib/psiphon/instances/ai"
assert_file_absent "ai runtime dir removed" "$ROOT/tmp/psiphon/instances/ai"
if test_pid_alive "$_def_sup_rb"; then
    pass "default remains running after deleting ai"
else
    fail "default stopped when deleting ai"
fi

# Delete media cleanly too
p3_run_cli instance delete media --yes
assert_rc "instance delete media --yes exits 0" 0 "$WD_RC"

finish_tests
