#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# shellcheck disable=SC2016  # literal Markdown backticks in README assertions
# Coverage (v0.1.1): DPI-friendly config template (DisableTactics=false, no
# protocol whitelist, no EmitDiagnosticNotices), 90s grace/readiness defaults
# in settings and scripts, including the watchdogd initial-grace fallback when
# the key is absent from settings.conf.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

TEMPLATE_FILE="$REPO_DIR/etc/psiphon/psiphon.config.in"
DEFAULT_SETTINGS="$REPO_DIR/etc/psiphon/settings.conf"

# ---------------------------------------------------------------------------
# 1. DPI-friendly Psiphon config template
# ---------------------------------------------------------------------------
printf '\n--- psiphon.config.in DPI defaults ---\n'
assert_file_contains "template enables server tactics: DisableTactics=false" \
    "$TEMPLATE_FILE" '"DisableTactics": false'
assert_file_not_contains "template no longer has DisableTactics=true" \
    "$TEMPLATE_FILE" '"DisableTactics": true'
assert_file_not_contains "template has no LimitTunnelProtocols block" \
    "$TEMPLATE_FILE" 'LimitTunnelProtocols'
assert_file_not_contains "template does not force EmitDiagnosticNotices" \
    "$TEMPLATE_FILE" 'EmitDiagnosticNotices'
assert_file_contains "template keeps working NetworkID" \
    "$TEMPLATE_FILE" '"NetworkID": "949F2E962ED7A9165B81E977A3B4758B"'
assert_file_contains "template keeps working PropagationChannelId" \
    "$TEMPLATE_FILE" '"PropagationChannelId": "92AACC5BABE0944C"'
assert_file_contains "template keeps working SponsorId" \
    "$TEMPLATE_FILE" '"SponsorId": "1BC527D3D09985CF"'
assert_file_contains "template keeps working RemoteServerListURLs" \
    "$TEMPLATE_FILE" '"RemoteServerListURLs": ['
assert_file_contains "template keeps working UseIndistinguishableTLS" \
    "$TEMPLATE_FILE" '"UseIndistinguishableTLS": true'
assert_file_not_contains "template omits ListenInterface (loopback default)" \
    "$TEMPLATE_FILE" '"ListenInterface"'
assert_file_contains "template keeps SOCKS port placeholder" \
    "$TEMPLATE_FILE" '"LocalSocksProxyPort": @SOCKS_PORT@'

# ---------------------------------------------------------------------------
# 2. 90-second defaults for startup grace and post-rotation readiness
# ---------------------------------------------------------------------------
printf '\n--- 90s timeout defaults in settings and scripts ---\n'
assert_file_contains "settings.conf STARTUP_GRACE_SEC=90" \
    "$DEFAULT_SETTINGS" "STARTUP_GRACE_SEC=90"
assert_file_contains "settings.conf TUNNEL_READY_TIMEOUT_SEC=90" \
    "$DEFAULT_SETTINGS" "TUNNEL_READY_TIMEOUT_SEC=90"
assert_file_contains "watchdog default STARTUP_GRACE_SEC=90" \
    "$REPO_DIR/sbin/psiphon-watchdog" 'STARTUP_GRACE_SEC="90"'
assert_file_contains "watchdog default TUNNEL_READY_TIMEOUT_SEC=90" \
    "$REPO_DIR/sbin/psiphon-watchdog" 'TUNNEL_READY_TIMEOUT_SEC="90"'
assert_file_contains "watchdog validation fallback grace=90" \
    "$REPO_DIR/sbin/psiphon-watchdog" 'STARTUP_GRACE_SEC=90'
assert_file_contains "watchdog validation fallback readiness=90" \
    "$REPO_DIR/sbin/psiphon-watchdog" 'TUNNEL_READY_TIMEOUT_SEC=90'
assert_file_contains "watchdogd default grace=90" \
    "$REPO_DIR/sbin/psiphon-watchdogd" 'STARTUP_GRACE_SEC="90"'
assert_file_contains "watchdogd default readiness=90" \
    "$REPO_DIR/sbin/psiphon-watchdogd" 'TUNNEL_READY_TIMEOUT_SEC="90"'
assert_file_contains "CLI fallback grace=90" \
    "$REPO_DIR/bin/psiphon" 'STARTUP_GRACE_SEC="90"'
assert_file_contains "CLI fallback readiness=90" \
    "$REPO_DIR/bin/psiphon" 'TUNNEL_READY_TIMEOUT_SEC="90"'
assert_file_contains "README documents grace default 90" \
    "$REPO_DIR/README.md" '`STARTUP_GRACE_SEC` | `90`'
assert_file_contains "README documents readiness default 90" \
    "$REPO_DIR/README.md" '`TUNNEL_READY_TIMEOUT_SEC` | `90`'

# ---------------------------------------------------------------------------
# 3. Behavior: watchdogd initial grace is 90s with the shipped settings.conf
#    (no fast test overrides), and still 90 if the key is missing.
# ---------------------------------------------------------------------------
run_default_grace_check() {
    _rdgc_label=$1
    "$WATCHDOGD_BIN" </dev/null > "$ROOT/wd.out" 2>&1 &
    _rdgc_pid=$!
    track_pid "$_rdgc_pid"
    wait_for_file "$DAEMON_STATE" 50 || true
    assert_file_exists "$_rdgc_label: initial daemon state written" "$DAEMON_STATE"
    assert_eq "$_rdgc_label: initial delay is 90s" "90" \
        "$(kv_get "$DAEMON_STATE" last_delay_sec)"
    _rdgc_upd=$(kv_get "$DAEMON_STATE" updated)
    _rdgc_next=$(kv_get "$DAEMON_STATE" next_run)
    assert_eq "$_rdgc_label: next_run - updated is 90s" "90" \
        "$((_rdgc_next - _rdgc_upd))"
    if test_pid_alive "$_rdgc_pid"; then
        pass "$_rdgc_label: daemon still alive during initial grace"
    else
        fail "$_rdgc_label: daemon still alive during initial grace"
    fi
    kill -TERM "$_rdgc_pid" 2>/dev/null || true
    if wait_pid_gone "$_rdgc_pid" 50; then
        pass "$_rdgc_label: daemon exits on SIGTERM during grace"
    else
        fail "$_rdgc_label: daemon exits on SIGTERM during grace"
    fi
    assert_file_absent "$_rdgc_label: pidfile removed" "$RUN_DIR/watchdogd.pid"
    assert_file_absent "$_rdgc_label: daemon lock removed" "$RUN_DIR/watchdog.lock"
}

printf '\n--- watchdogd initial grace uses 90s default ---\n'
create_root
run_default_grace_check "shipped settings"

printf '\n--- watchdogd initial grace falls back to 90s when key is missing ---\n'
reset_runtime
awk '!/^STARTUP_GRACE_SEC=/' "$SETTINGS" > "$SETTINGS.tmp"
mv -f "$SETTINGS.tmp" "$SETTINGS"
chmod 600 "$SETTINGS"
assert_file_not_contains "test settings has no STARTUP_GRACE_SEC key" \
    "$SETTINGS" "STARTUP_GRACE_SEC="
run_default_grace_check "missing key fallback"

finish_tests
