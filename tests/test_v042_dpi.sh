#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # python snippets
# Coverage (v0.4.2): opt-in experimental DPI protection profile:
# - DPI_PROTECTION config default/migration/validation/persistence
# - psiphon-run JSON rendering (upstream default unchanged; experimental fields)
# - CLI config schema/set/effect/restart_required, doctor warnings
# - status --json/--kv diagnostics (protocol, timing, attempts/failures/reconnects,
#   fragmentor count, error class; no raw sensitive diagnostics)
# - TUI proxy settings visibility/selection and labels
# - installer --dpi-protection flag and update preservation/backward compatibility

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

iso_utc_at() {
    python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z'))" "$1"
}

run_psiphon_run_capture() {
    cat > "$PREFIX/sbin/psiphon-tunnel-core" <<'STUB'
#!/bin/sh
exit 0
STUB
    chmod 755 "$PREFIX/sbin/psiphon-tunnel-core"
    PSIPHON_ROOT="$ROOT" "$TEST_SHELL_BIN" "$PREFIX/sbin/psiphon-run" > "$ROOT/run.out" 2> "$ROOT/run.err"
    RUN_RC=$?
}

cfg_json() {
    python3 - "$PREFIX/etc/psiphon/psiphon.config" "$1" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
k = sys.argv[2]
if k not in d:
    print("__MISSING__")
else:
    v = d[k]
    if isinstance(v, bool):
        print("true" if v else "false")
    elif isinstance(v, list):
        print(",".join(str(x) for x in v))
    else:
        print(v)
PY
}

# ---------------------------------------------------------------------------
# 1. Config defaults, schema, set/validation, migration
# ---------------------------------------------------------------------------
printf '\n--- DPI_PROTECTION config integration and migration ---\n'
create_root
reset_runtime
awk '!/^DPI_PROTECTION=/' "$SETTINGS" > "$SETTINGS.tmp" && mv -f "$SETTINGS.tmp" "$SETTINGS"
chmod 600 "$SETTINGS"
run_cli config schema
assert_rc "config schema exits 0 with legacy settings" 0 "$WD_RC"
assert_contains "schema lists DPI_PROTECTION" "$(cat "$ROOT/out")" "DPI_PROTECTION	default	default	default|experimental	restart-service	1"
_bad_cols=$(awk -F "$(printf '\t')" 'NF != 6 { c++ } END { print c + 0 }' "$ROOT/out")
assert_eq "config schema keeps 6 columns" "0" "$_bad_cols"

run_cli status --kv
assert_file_contains "legacy settings default DPI mode" "$ROOT/out" "protocol.dpi_protection=default"
assert_file_contains "legacy settings config valid" "$ROOT/out" "config.valid=1"

run_cli config set DPI_PROTECTION experimental
assert_rc "config set DPI_PROTECTION experimental exits 0" 0 "$WD_RC"
assert_contains "config set reports restart effect" "$(cat "$ROOT/out")" "effect=restart-service"
assert_eq "settings stores experimental" "experimental" "$(kv_get "$SETTINGS" DPI_PROTECTION)"
assert_file_contains "config set reports restart_required field" "$ROOT/out" "restart_required="
assert_file_mode "settings mode stays 600" "$SETTINGS" "-rw-------"
assert_file_contains "settings comments preserved" "$SETTINGS" "# DPI protection mode:"
run_cli config set DPI_PROTECTION bogus
assert_rc "config set rejects invalid DPI mode rc2" 2 "$WD_RC"
assert_eq "invalid DPI mode leaves settings unchanged" "experimental" "$(kv_get "$SETTINGS" DPI_PROTECTION)"
run_cli config set DPI_PROTECTION ""
assert_rc "config set rejects empty DPI mode rc2" 2 "$WD_RC"

run_cli config set DPI_PROTECTION default
assert_rc "config set DPI_PROTECTION default exits 0" 0 "$WD_RC"
assert_eq "settings stores default" "default" "$(kv_get "$SETTINGS" DPI_PROTECTION)"

# ---------------------------------------------------------------------------
# 2. psiphon-run rendering: default unchanged, experimental central profile
# ---------------------------------------------------------------------------
printf '\n--- psiphon-run DPI profile rendering ---\n'
reset_runtime
settings_set DPI_PROTECTION default
run_psiphon_run_capture
assert_rc "psiphon-run default exits 0" 0 "$RUN_RC"
assert_eq "default has no FragmentorProbability" "__MISSING__" "$(cfg_json FragmentorProbability)"
assert_eq "default has no FragmentorMaxTotalBytes" "__MISSING__" "$(cfg_json FragmentorMaxTotalBytes)"
assert_eq "default has no TLSFragmentClientHelloProbability" "__MISSING__" "$(cfg_json TLSFragmentClientHelloProbability)"
assert_eq "default has no ObfuscatedSSHMinPadding" "__MISSING__" "$(cfg_json ObfuscatedSSHMinPadding)"
assert_eq "default has no EmitDiagnosticNotices" "__MISSING__" "$(cfg_json EmitDiagnosticNotices)"
assert_eq "default DisableTactics false" "false" "$(cfg_json DisableTactics)"
assert_eq "default omits LimitTunnelProtocols" "__MISSING__" "$(cfg_json LimitTunnelProtocols)"
assert_eq "default omits DisableReplay" "__MISSING__" "$(cfg_json DisableReplay)"

settings_set DPI_PROTECTION experimental
run_psiphon_run_capture
assert_rc "psiphon-run experimental exits 0" 0 "$RUN_RC"
assert_file_mode "experimental rendered config mode 600" "$PREFIX/etc/psiphon/psiphon.config" "-rw-------"
assert_eq "experimental FragmentorProbability" "1.0" "$(cfg_json FragmentorProbability)"
assert_eq "experimental FragmentorMinTotalBytes" "1024" "$(cfg_json FragmentorMinTotalBytes)"
assert_eq "experimental FragmentorMaxTotalBytes" "2048" "$(cfg_json FragmentorMaxTotalBytes)"
assert_eq "experimental FragmentorMinWriteBytes" "64" "$(cfg_json FragmentorMinWriteBytes)"
assert_eq "experimental FragmentorMaxWriteBytes" "192" "$(cfg_json FragmentorMaxWriteBytes)"
assert_eq "experimental FragmentorMinDelayMicroseconds" "1000" "$(cfg_json FragmentorMinDelayMicroseconds)"
assert_eq "experimental FragmentorMaxDelayMicroseconds" "5000" "$(cfg_json FragmentorMaxDelayMicroseconds)"
assert_eq "experimental TLSFragmentClientHelloProbability" "1.0" "$(cfg_json TLSFragmentClientHelloProbability)"
assert_eq "experimental TLSTunnelTrafficShapingProbability" "1.0" "$(cfg_json TLSTunnelTrafficShapingProbability)"
assert_eq "experimental TLSTunnelMinTLSPadding" "128" "$(cfg_json TLSTunnelMinTLSPadding)"
assert_eq "experimental TLSTunnelMaxTLSPadding" "512" "$(cfg_json TLSTunnelMaxTLSPadding)"
assert_eq "experimental MeekTrafficShapingProbability" "1.0" "$(cfg_json MeekTrafficShapingProbability)"
assert_eq "experimental MeekMinTLSPadding" "128" "$(cfg_json MeekMinTLSPadding)"
assert_eq "experimental MeekMaxTLSPadding" "512" "$(cfg_json MeekMaxTLSPadding)"
assert_eq "experimental ObfuscatedSSHMinPadding" "512" "$(cfg_json ObfuscatedSSHMinPadding)"
assert_eq "experimental ObfuscatedSSHMaxPadding" "8192" "$(cfg_json ObfuscatedSSHMaxPadding)"
assert_eq "experimental EmitDiagnosticNotices" "true" "$(cfg_json EmitDiagnosticNotices)"
assert_eq "experimental does not set network parameters" "__MISSING__" "$(cfg_json EmitDiagnosticNetworkParameters)"
assert_eq "experimental keeps tactics enabled" "false" "$(cfg_json DisableTactics)"
assert_eq "experimental does not limit protocols" "__MISSING__" "$(cfg_json LimitTunnelProtocols)"
assert_eq "experimental does not disable replay" "__MISSING__" "$(cfg_json DisableReplay)"
assert_eq "experimental keeps UpstreamProxyUrl" "" "$(cfg_json UpstreamProxyUrl)"

settings_set DISABLE_TACTICS 1
settings_set PROTOCOL_POLICY direct-tcp
run_psiphon_run_capture
assert_rc "psiphon-run experimental + policy exits 0" 0 "$RUN_RC"
assert_eq "experimental respects DISABLE_TACTICS=1" "true" "$(cfg_json DisableTactics)"
assert_contains "experimental respects PROTOCOL_POLICY LimitTunnelProtocols" \
    "$(cfg_json LimitTunnelProtocols)" "TLS-OSSH"
assert_not_contains "experimental direct-tcp still excludes QUIC-OSSH" \
    "$(cfg_json LimitTunnelProtocols)" "QUIC-OSSH"
settings_set PROTOCOL_POLICY dpi-auto
settings_set DISABLE_TACTICS 0
settings_set DPI_PROTECTION default
run_psiphon_run_capture
assert_rc "psiphon-run switched back to default exits 0" 0 "$RUN_RC"
assert_eq "switching back removes FragmentorMaxTotalBytes" "__MISSING__" "$(cfg_json FragmentorMaxTotalBytes)"
assert_eq "switching back removes EmitDiagnosticNotices" "__MISSING__" "$(cfg_json EmitDiagnosticNotices)"

settings_set DPI_PROTECTION bogus
run_psiphon_run_capture
assert_rc "psiphon-run rejects invalid DPI_PROTECTION" 1 "$RUN_RC"
assert_contains "psiphon-run invalid DPI error" "$(cat "$ROOT/run.err")" "DPI_PROTECTION"
settings_set DPI_PROTECTION default

# ---------------------------------------------------------------------------
# 3. Doctor output and warnings
# ---------------------------------------------------------------------------
printf '\n--- doctor DPI diagnostics ---\n'
settings_set DPI_PROTECTION experimental
run_psiphon_run_capture
run_cli doctor
assert_file_contains "doctor reports experimental profile" "$ROOT/out" "dpi: protection=experimental"
assert_file_contains "doctor mentions experimental guarantee caveat" "$ROOT/out" "no DPI-bypass guarantee"
settings_set DISABLE_TACTICS 1
run_cli doctor
assert_file_contains "doctor warns experimental + DISABLE_TACTICS" "$ROOT/out" "experimental with DISABLE_TACTICS=1"
settings_set DISABLE_TACTICS 0
settings_set DPI_PROTECTION default
run_cli doctor
assert_file_contains "doctor warns restart needed for rendered DPI config" "$ROOT/out" "restart service to apply"

# ---------------------------------------------------------------------------
# 4. status diagnostics from sanitized core notices
# ---------------------------------------------------------------------------
printf '\n--- status DPI diagnostics (whitelisted fields only) ---\n'
setup_watchdog_case
settings_set DPI_PROTECTION experimental
cat > "$PREFIX/etc/psiphon/psiphon.config" <<'CFG'
{
  "DisableTactics": false,
  "FragmentorMaxTotalBytes": 2048,
  "UseIndistinguishableTLS": true
}
CFG
_now=$(date +%s)
_started=$((_now - 40))
_ts_info1=$(iso_utc_at $((_now - 38)))
_ts_conn1=$(iso_utc_at $((_now - 30)))
_ts_warn=$(iso_utc_at $((_now - 20)))
_ts_frag=$(iso_utc_at $((_now - 19)))
_ts_warn2=$(iso_utc_at $((_now - 12)))
_ts_conn2=$(iso_utc_at $((_now - 10)))
_ts_info2=$(iso_utc_at $((_now - 5)))
{
    printf 'psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810\n'
    printf '{"noticeType":"Info","timestamp":"%s","data":{"message":"start establishing"}}\n' "$_ts_info1"
    printf '{"noticeType":"ConnectingServer","timestamp":"%s","data":{"protocol":"TLS-OSSH","isReplay":false,"region":"NL","diagnosticID":"SERVERID1"}}\n' "$_ts_conn1"
    printf '{"noticeType":"Info","timestamp":"%s","data":{"message":"failed to connect to SERVERID1: SECRET-RAW-ERROR dial tcp 203.0.113.9:443: i/o timeout"}}\n' "$_ts_warn"
    printf '{"noticeType":"Fragmentor","timestamp":"%s","data":{"message":"fragment 1200 bytes: [1ms] 90 ..."}}\n' "$_ts_frag"
    printf '{"noticeType":"Warning","timestamp":"%s","data":{"message":"failed to activate SERVERID1: SECRET-RAW-ERROR connection refused"}}\n' "$_ts_warn2"
    printf '{"noticeType":"ConnectedServer","timestamp":"%s","data":{"protocol":"TLS-OSSH","isReplay":false,"region":"NL","diagnosticID":"SERVERID1"}}\n' "$_ts_conn2"
    printf '{"noticeType":"Info","timestamp":"%s","data":{"message":"start establishing"}}\n' "$_ts_info2"
} > "$LOG_DIR/client.log"
cat > "$RUN_DIR/supervisor.state" <<STATE_EOF
state=running
generation=1
restarts=1
last_exit=
backoff=0
updated=$_started
client_started=$_started
started=$_started
STATE_EOF
printf '1\n' > "$RUN_DIR/generation"

run_cli status --kv
assert_rc "status --kv with diagnostics exits 0" 0 "$WD_RC"
assert_file_contains "kv dpi_protection experimental" "$ROOT/out" "protocol.dpi_protection=experimental"
assert_file_contains "kv dpi_protection_active experimental" "$ROOT/out" "protocol.dpi_protection_active=experimental"
assert_file_contains "kv dpi_restart_required=0" "$ROOT/out" "protocol.dpi_restart_required=0"
assert_file_contains "kv transport TLS-OSSH" "$ROOT/out" "protocol.transport=TLS-OSSH"
assert_file_contains "kv is_replay=0" "$ROOT/out" "protocol.is_replay=0"
assert_file_contains "kv establish_sec=30" "$ROOT/out" "protocol.establish_sec=30"
assert_file_contains "kv dial_attempts=1" "$ROOT/out" "protocol.dial_attempts=1"
assert_file_contains "kv dial_successes=1" "$ROOT/out" "protocol.dial_successes=1"
assert_file_contains "kv dial_failures=2" "$ROOT/out" "protocol.dial_failures=2"
assert_file_contains "kv reconnects=1" "$ROOT/out" "protocol.reconnects=1"
assert_file_contains "kv fragmentor_events=1" "$ROOT/out" "protocol.fragmentor_events=1"
assert_file_contains "kv last_connect_error=refused" "$ROOT/out" "protocol.last_connect_error=refused"
assert_not_contains "status kv does not leak raw warning message" "$ROOT/out" "SECRET-RAW-ERROR"
assert_not_contains "status kv does not leak server IP" "$ROOT/out" "203.0.113.9"
assert_not_contains "status kv does not leak diagnosticID" "$ROOT/out" "SERVERID1"

run_cli status --json
assert_rc "status --json with diagnostics exits 0" 0 "$WD_RC"
if python3 - "$ROOT/out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
p = d["protocol"]
assert p["dpi_protection"] == "experimental", p
assert p["dpi_protection_active"] == "experimental", p
assert p["dpi_restart_required"] is False, p
assert p["transport"] == "TLS-OSSH", p
assert p["is_replay"] is False, p
assert p["establish_sec"] == 30, p
assert p["dial_attempts"] == 1, p
assert p["dial_successes"] == 1, p
assert p["dial_failures"] == 2, p
assert p["reconnects"] == 1, p
assert p["fragmentor_events"] == 1, p
assert p["last_connect_error"] == "refused", p
raw = open(sys.argv[1]).read()
assert "SECRET-RAW-ERROR" not in raw
assert "SERVERID1" not in raw
PY
then
    pass "status --json exposes safe DPI diagnostic fields"
else
    fail "status --json DPI fields check failed: $(cat "$ROOT/out")"
fi

settings_set DPI_PROTECTION default
run_cli status --kv
assert_file_contains "configured default vs active experimental restart required" \
    "$ROOT/out" "protocol.dpi_restart_required=1"
assert_file_contains "active stays experimental until restart" \
    "$ROOT/out" "protocol.dpi_protection_active=experimental"
cat > "$PREFIX/etc/psiphon/psiphon.config" <<'CFG'
{
  "DisableTactics": false,
  "UseIndistinguishableTLS": true
}
CFG
run_cli status --kv
assert_file_contains "active default after rendered config switch" \
    "$ROOT/out" "protocol.dpi_protection_active=default"
assert_file_contains "restart not required after match" "$ROOT/out" "protocol.dpi_restart_required=0"
assert_file_contains "default mode transport empty" "$ROOT/out" "protocol.transport="
run_cli status --json
if python3 - "$ROOT/out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
p = d["protocol"]
assert p["dpi_protection"] == "default", p
assert p["dpi_protection_active"] == "default", p
assert p["transport"] is None and p["establish_sec"] is None and p["dial_attempts"] is None, p
PY
then
    pass "status --json default mode uses null diagnostics"
else
    fail "status --json default mode diagnostics not null"
fi

# ---------------------------------------------------------------------------
# 5. TUI proxy settings: visibility + localized display + schema selection
# ---------------------------------------------------------------------------
printf '\n--- TUI DPI protection visibility ---\n'
_tui_dir="$ROOT/tui_dpi"
mkdir -p "$_tui_dir"
cp "$TESTS_DIR/fixtures/tui/status_connected.kv" "$_tui_dir/status.kv"
{
    cat "$TESTS_DIR/fixtures/tui/config.schema.tsv"
    printf 'PROTOCOL_POLICY\tdpi-auto\tdpi-auto\tdpi-auto|no-inproxy|direct-tcp\trestart-service\t1\n'
    printf 'DISABLE_TACTICS\t0\t0\t0|1\trestart-service\t1\n'
    printf 'DPI_PROTECTION\texperimental\tdefault\tdefault|experimental\trestart-service\t1\n'
} > "$_tui_dir/config.schema.tsv"
env MOCK_TUI_STATE="$_tui_dir" PSIPHON_TUI_BACKEND="$TESTS_DIR/mock-psiphon-backend.sh" \
    PSIPHON_PLAIN=1 NO_COLOR=1 PSIPHON_ASCII=0 PSIPHON_LANG=en TERM=xterm COLUMNS=80 \
    "$TEST_SHELL_BIN" "$TESTS_DIR/tui_render_fixture.sh" proxy > "$_tui_dir/proxy.out" 2> "$_tui_dir/proxy.err"
assert_rc "TUI proxy render with DPI row exits 0" 0 "$?"
assert_file_contains "TUI proxy shows DPI label" "$_tui_dir/proxy.out" "DPI protection"
assert_file_contains "TUI proxy shows Experimental value" "$_tui_dir/proxy.out" "Experimental"
env MOCK_TUI_STATE="$_tui_dir" PSIPHON_TUI_BACKEND="$TESTS_DIR/mock-psiphon-backend.sh" \
    PSIPHON_PLAIN=1 NO_COLOR=1 PSIPHON_ASCII=0 PSIPHON_LANG=ru TERM=xterm COLUMNS=80 \
    "$TEST_SHELL_BIN" "$TESTS_DIR/tui_render_fixture.sh" proxy > "$_tui_dir/proxy-ru.out" 2> "$_tui_dir/proxy-ru.err"
assert_rc "TUI proxy render RU exits 0" 0 "$?"
assert_file_contains "TUI proxy shows Russian DPI label" "$_tui_dir/proxy-ru.out" "DPI-защита"
assert_file_contains "TUI proxy shows Russian experimental value" "$_tui_dir/proxy-ru.out" "Экспериментально"

_tui_sel="$ROOT/tui_sel.sh"
cat > "$_tui_sel" <<'SEL'
#!/bin/sh
set -u
REPO_DIR=$1
STATE_DIR=$2
. "$REPO_DIR/lib/ui.sh"
. "$REPO_DIR/lib/i18n.sh"
. "$REPO_DIR/lib/countries.sh"
. "$REPO_DIR/lib/tui.sh"
TUI_TMP="$STATE_DIR/work"
mkdir -p "$TUI_TMP"
cp "$STATE_DIR/config.schema.tsv" "$TUI_TMP/schema.tsv"
tui_schema_select "SOCKS_PORT HTTP_ENABLED HTTP_PORT SSH_CHANNEL_WINDOW TUNNEL_POOL_SIZE PROTOCOL_POLICY DISABLE_TACTICS DPI_PROTECTION" 7 || exit 1
printf '%s|%s|%s\n' "$D_KEY" "$D_VALUE" "$D_ALLOWED"
SEL
chmod 755 "$_tui_sel"
_tui_sel_out=$("$TEST_SHELL_BIN" "$_tui_sel" "$REPO_DIR" "$_tui_dir" 2>/dev/null)
assert_eq "TUI settings filter selects DPI_PROTECTION row" "DPI_PROTECTION|experimental|default|experimental" "$_tui_sel_out"

# ---------------------------------------------------------------------------
# 6. Installer flag, update preservation and old-settings compatibility
# ---------------------------------------------------------------------------
printf '\n--- installer --dpi-protection and update persistence ---\n'
p3_root_new
p3_make_release 0.4.2 working
p3_set_latest 0.4.2
p3_run_install --version 0.4.2 --no-watchdog --dpi-protection experimental
assert_rc "fresh install --dpi-protection experimental exits 0" 0 "$WD_RC"
assert_eq "installer writes DPI_PROTECTION" '"experimental"' "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
assert_file_mode "installer settings mode 600" "$P3_SETTINGS" "-rw-------"

p3_make_release 0.4.3 working
p3_set_latest 0.4.3
cp "$P3_SETTINGS" "$ROOT/settings.expected"
p3_run_cli update --version 0.4.3
assert_rc "update 0.4.2 -> 0.4.3 exits 0" 0 "$WD_RC"
assert_files_equal "update preserves experimental DPI_PROTECTION bytes" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_eq "experimental mode persisted across update" '"experimental"' \
    "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"

p3_make_release 0.4.4 working
p3_set_latest 0.4.4
p3_run_install --update --version 0.4.4 --dpi-protection default
assert_rc "update rejects --dpi-protection rc2" 2 "$WD_RC"
assert_eq "rejected update flag leaves current version" "0.4.3" \
    "$(cat "$P3_CURRENT_FILE")"
assert_eq "rejected update flag leaves DPI_PROTECTION" '"experimental"' \
    "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
p3_stop_service

p3_root_new
p3_make_release 0.4.1 working
p3_make_release 0.4.2 working
p3_set_latest 0.4.2
p3_run_install --version 0.4.1 --no-watchdog
assert_rc "legacy baseline 0.4.1 install exits 0" 0 "$WD_RC"
awk '!/^# DPI protection mode:|^# \(native Psiphon|^DPI_PROTECTION=/' "$P3_SETTINGS" > "$P3_SETTINGS.tmp"
mv -f "$P3_SETTINGS.tmp" "$P3_SETTINGS"
chmod 600 "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
p3_clear_mock_logs
p3_run_install --update --version 0.4.2
assert_rc "update legacy settings -> 0.4.2 exits 0" 0 "$WD_RC"
assert_files_equal "legacy settings bytes preserved across update" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_eq "legacy settings still has no DPI key" "" "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
p3_run_cli config set DPI_PROTECTION experimental
assert_rc "new CLI can add DPI_PROTECTION to legacy settings" 0 "$WD_RC"
assert_eq "legacy settings updated with experimental" "experimental" \
    "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
assert_contains "config set on legacy reports restart-service" "$(cat "$ROOT/out")" "effect=restart-service"
p3_stop_service

# Failed reinstall with --dpi-protection restores settings snapshot.
p3_root_new
p3_make_release 0.4.2 working
p3_make_release 0.4.3 broken
p3_set_latest 0.4.3
p3_run_install --version 0.4.2 --no-watchdog
assert_rc "DPI flag rollback baseline install exits 0" 0 "$WD_RC"
kv_set "$P3_SETTINGS" DPI_PROTECTION default
printf '# dpi-rollback sentinel\n' >> "$P3_SETTINGS"
cp "$P3_SETTINGS" "$ROOT/settings.expected"
p3_run_install --version 0.4.3 --dpi-protection experimental
assert_ne "broken 0.4.3 reinstall with --dpi-protection fails" "0" "$WD_RC"
assert_files_equal "failed --dpi-protection reinstall restores settings snapshot" \
    "$ROOT/settings.expected" "$P3_SETTINGS"
assert_eq "failed reinstall keeps DPI_PROTECTION default" "default" \
    "$(kv_get "$P3_SETTINGS" DPI_PROTECTION)"
assert_eq "failed reinstall rolls back current version" "0.4.2" \
    "$(cat "$P3_CURRENT_FILE")"
p3_stop_service

finish_tests
