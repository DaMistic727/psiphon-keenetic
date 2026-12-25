#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# Coverage (P1-4 CLI, TUI, JSON/KV API, Installer Flags & v0.2.2<->v0.3.0 Migration):
# - psiphon check --service youtube|gemini|aistudio|custom|all|invalid
# - psiphon speedtest --parallel 1..4 --json (with graceful fallback)
# - Additive status --json (schema_version=1) & status --kv fields + stale hiding
# - TUI rendering of Server region, Active tunnels, Region pool, Services, new settings
# - install.sh optional flags (--region DE,NL,FR, --profile, --turbo, --seek-gl-ru, --protocol-policy)
# - Transactional v0.2.2 -> v0.3.0 -> v0.2.2 update & rollback with zero broken symlinks

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"
. "$TESTS_DIR/lib_p3.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/cli.out" 2> "$ROOT/cli.err"
    CLI_RC=$?
    return 0
}

# ---------------------------------------------------------------------------
# 1. psiphon check --service <svc>
# ---------------------------------------------------------------------------
printf '\n--- psiphon check --service ---\n'
setup_watchdog_case
settings_set CUSTOM_CHECK_URL "https://custom.example.test/health"
settings_set CUSTOM_CHECK_EXPECT_CODE 200
settings_set CUSTOM_CHECK_EXPECT_SUBSTR "OK-HEALTHY"
curl_conf_set google_gl=DE
curl_conf_set 'gem_stream_body=["wrb.fr",null,"SWML_DESCRIPTION Berlin"]'
curl_conf_set aistudio_http=200
curl_conf_set custom_http=200
curl_conf_set custom_body="OK-HEALTHY"

run_cli check --service youtube
assert_rc "check --service youtube exits 0" 0 "$CLI_RC"
assert_file_contains "check --service youtube prints verdict=ok" "$ROOT/cli.out" "verdict=ok"

run_cli check --service gemini
assert_rc "check --service gemini exits 0" 0 "$CLI_RC"
assert_file_contains "check --service gemini prints verdict=ok" "$ROOT/cli.out" "verdict=ok"

run_cli check --service aistudio
assert_rc "check --service aistudio exits 0" 0 "$CLI_RC"
assert_file_contains "check --service aistudio prints verdict=ok" "$ROOT/cli.out" "verdict=ok"

run_cli check --service custom
assert_rc "check --service custom exits 0" 0 "$CLI_RC"
assert_file_contains "check --service custom prints verdict=ok" "$ROOT/cli.out" "verdict=ok"

run_cli check --service all
assert_rc "check --service all exits 0 when healthy" 0 "$CLI_RC"
assert_file_contains "check --service all includes youtube" "$ROOT/cli.out" "youtube:"
assert_file_contains "check --service all includes gemini" "$ROOT/cli.out" "gemini:"
assert_file_contains "check --service all includes aistudio" "$ROOT/cli.out" "aistudio:"
assert_file_contains "check --service all includes custom" "$ROOT/cli.out" "custom:"

curl_conf_set 'gem_stream_body=["wrb.fr",null,"BardErrorInfo",[1060,null]]'
run_cli check --service gemini
assert_rc "check --service gemini refused propagates exit 1" 1 "$CLI_RC"
assert_file_contains "check --service gemini prints gemini-refused" "$ROOT/cli.out" "verdict=gemini-refused"

run_cli check --service invalid_svc
assert_rc "check --service invalid exits 2" 2 "$CLI_RC"

# ---------------------------------------------------------------------------
# 2. psiphon speedtest --parallel 1..4 --json
# ---------------------------------------------------------------------------
printf '\n--- psiphon speedtest --parallel ---\n'
setup_watchdog_case
_now=$(date +%s)
seed_core_state state=OK last_result=ok last_reason=ok \
    last_check="$_now" last_success="$_now" \
    last_exit_ip=198.51.100.10 last_country=DE generation=1 updated="$_now"
seed_net_tcp loopback
curl_conf_set speed_rc=0
curl_conf_set speed_http=200
curl_conf_set speed_size=1048576
curl_conf_set speed_start=0.05
curl_conf_set speed_total=0.50

run_cli speedtest --size 1 --parallel 2 --json
assert_rc "speedtest --size 1 --parallel 2 --json exits 0" 0 "$CLI_RC"
assert_file_contains "speedtest JSON includes ok:true" "$ROOT/cli.out" '"ok":true'
assert_file_contains "speedtest JSON includes parallel field" "$ROOT/cli.out" '"parallel":'
assert_file_contains "speedtest JSON includes parallel_requested:2" "$ROOT/cli.out" '"parallel_requested":2'

run_cli speedtest --size 1 --parallel 9 --json
assert_rc "speedtest --parallel 9 rejected with exit 2" 2 "$CLI_RC"

# ---------------------------------------------------------------------------
# 3. Additive status --json (schema_version=1) & status --kv
# ---------------------------------------------------------------------------
printf '\n--- additive status --json & status --kv ---\n'
setup_watchdog_case
settings_set REGION_POOL "DE NL FR"
settings_set WATCHDOG_PROFILE ai
settings_set BULK_TEST_MB 1
settings_set TURBO_MODE 1
settings_set PROTOCOL_POLICY no-inproxy
settings_set DISABLE_TACTICS 1
_now=$(date +%s)
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=NL
last_good_region=DE
pool_failures=0
pool_exhausted_at=0
EOF
cat > "$STATE_FILE" <<EOF
state=OK
last_result=ok
last_reason=ok
last_check=$_now
last_success=$_now
last_exit_ip=198.51.100.55
last_country=NL
last_google_country=NL
last_google_check=$_now
last_youtube_check=$_now
last_youtube_verdict=ok
last_gemini_check=$_now
last_gemini_verdict=ok
last_aistudio_check=$_now
last_aistudio_verdict=inconclusive
last_custom_check=0
last_custom_verdict=
last_server_region=NL
last_tunnels_count=1
slow_fail_count=0
generation=1
rotation_performed=0
rotation_count=0
rotation_suppressed=0
last_rotation_at=0
last_wan_ok=$_now
updated=$_now
last_error_class=none
EOF

run_cli status --json
assert_rc "status --json exits 0" 0 "$CLI_RC"
if python3 - "$ROOT/cli.out" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == 1
assert d["region"]["pool"] == "DE NL FR", d["region"]
assert d["region"]["active"] == "NL", d["region"]
assert d["region"]["last_good"] == "DE", d["region"]
assert d["watchdog"]["turbo_mode"] is True, d["watchdog"]
assert d["watchdog"]["checks_enabled"] == "youtube,gemini,aistudio", d["watchdog"]
assert d["services"]["youtube"] == "ok", d["services"]
assert d["services"]["gemini"] == "ok", d["services"]
assert d["services"]["aistudio"] == "inconclusive", d["services"]
assert d["services"]["custom"] is None, d["services"]
assert d["protocol"]["policy"] == "no-inproxy", d["protocol"]
assert d["protocol"]["disable_tactics"] is True, d["protocol"]
PY
then
    pass "status --json schema_version=1 has all additive P1-4 fields"
else
    fail "status --json additive P1-4 fields check failed: $(cat "$ROOT/cli.out")"
fi

run_cli status --kv
assert_rc "status --kv exits 0" 0 "$CLI_RC"
assert_file_contains "kv region.pool" "$ROOT/cli.out" "region.pool=DE NL FR"
assert_file_contains "kv region.active" "$ROOT/cli.out" "region.active=NL"
assert_file_contains "kv region.last_good" "$ROOT/cli.out" "region.last_good=DE"
assert_file_contains "kv watchdog.turbo_mode" "$ROOT/cli.out" "watchdog.turbo_mode=1"
assert_file_contains "kv watchdog.checks_enabled" "$ROOT/cli.out" "watchdog.checks_enabled=youtube,gemini,aistudio"
assert_file_contains "kv services.youtube" "$ROOT/cli.out" "services.youtube=ok"
assert_file_contains "kv services.gemini" "$ROOT/cli.out" "services.gemini=ok"
assert_file_contains "kv services.aistudio" "$ROOT/cli.out" "services.aistudio=inconclusive"
assert_file_contains "kv protocol.policy" "$ROOT/cli.out" "protocol.policy=no-inproxy"
assert_file_contains "kv protocol.disable_tactics" "$ROOT/cli.out" "protocol.disable_tactics=1"

# Generation mismatch makes services.* stale (must be null/empty).
printf '2\n' > "$RUN_DIR/generation"
run_cli status --kv
assert_file_contains "stale generation clears services.youtube in kv" "$ROOT/cli.out" "services.youtube="
assert_file_not_contains "stale generation does not leak services.youtube=ok" "$ROOT/cli.out" "services.youtube=ok"

# ---------------------------------------------------------------------------
# 4. TUI renders new P1 fields without breaking existing v0.2.0 fixtures
# ---------------------------------------------------------------------------
printf '\n--- TUI rendering of new P1 fields ---\n'
_tui_dir="$ROOT/tui_p1"
mkdir -p "$_tui_dir"
cp "$TESTS_DIR/fixtures/tui/status_connected.kv" "$_tui_dir/status.kv"
cat >> "$_tui_dir/status.kv" <<'EOF'
client.active_tunnels=1
tunnel.server_region=NL
region.pool=DE NL FR
region.active=NL
region.last_good=DE
watchdog.turbo_mode=1
watchdog.checks_enabled=youtube,gemini
services.youtube=ok
services.gemini=ok
protocol.policy=no-inproxy
protocol.disable_tactics=1
EOF
env MOCK_TUI_STATE="$_tui_dir" PSIPHON_TUI_BACKEND="$TESTS_DIR/mock-psiphon-backend.sh" \
    PSIPHON_PLAIN=1 NO_COLOR=1 PSIPHON_ASCII=0 PSIPHON_LANG=en TERM=xterm COLUMNS=80 \
    "$TEST_SHELL_BIN" "$TESTS_DIR/tui_render_fixture.sh" connection > "$_tui_dir/conn.out" 2> "$_tui_dir/conn.err"
assert_rc "TUI connection renders with P1 fields" 0 "$?"
assert_file_contains "TUI connection shows Server region" "$_tui_dir/conn.out" "NL"
assert_file_contains "TUI connection shows Region pool" "$_tui_dir/conn.out" "DE NL FR"
assert_file_contains "TUI connection shows Services verdicts" "$_tui_dir/conn.out" "youtube:ok"

# ---------------------------------------------------------------------------
# 5. install.sh optional P1 flags (--region DE,NL,FR, --profile, --turbo, --seek-gl-ru, --protocol-policy)
# ---------------------------------------------------------------------------
printf '\n--- install.sh optional P1 flags ---\n'
p3_root_new
p3_make_release 0.3.0 working
p3_set_latest 0.3.0
p3_run_install --region DE,NL,FR --profile ai --turbo --protocol-policy no-inproxy --version 0.3.0
assert_rc "install.sh with P1 flags exits 0" 0 "$WD_RC"
assert_eq "install.sh --region DE,NL,FR sets REGION_POOL" '"DE NL FR"' "$(kv_get "$P3_SETTINGS" REGION_POOL)"
assert_eq "install.sh --region DE,NL,FR keeps EGRESS_REGION empty" '""' "$(kv_get "$P3_SETTINGS" EGRESS_REGION)"
assert_eq "install.sh --profile ai sets WATCHDOG_PROFILE=ai" "ai" "$(kv_get "$P3_SETTINGS" WATCHDOG_PROFILE)"
assert_eq "install.sh --turbo sets TURBO_MODE=1" "1" "$(kv_get "$P3_SETTINGS" TURBO_MODE)"
assert_eq "install.sh --turbo sets BULK_TEST_MB=1" "1" "$(kv_get "$P3_SETTINGS" BULK_TEST_MB)"
assert_eq "install.sh --protocol-policy sets no-inproxy" '"no-inproxy"' "$(kv_get "$P3_SETTINGS" PROTOCOL_POLICY)"

# Contradiction: --seek-gl-ru with --profile ai must be rejected with rc 2
p3_run_install --seek-gl-ru --profile ai --version 0.3.0
assert_rc "install.sh rejects --seek-gl-ru with --profile ai" 2 "$WD_RC"

# Fresh install with --seek-gl-ru removes RU from DENY_REGIONS and sets SEEK_GL_RU=1
p3_root_new
p3_make_release 0.3.0 working
p3_set_latest 0.3.0
p3_run_install --seek-gl-ru --profile youtube --version 0.3.0
assert_rc "install.sh --seek-gl-ru --profile youtube exits 0" 0 "$WD_RC"
assert_eq "install.sh --seek-gl-ru sets SEEK_GL_RU=1" "1" "$(kv_get "$P3_SETTINGS" SEEK_GL_RU)"
assert_not_contains "install.sh --seek-gl-ru removes RU from DENY_REGIONS" \
    " $(kv_get "$P3_SETTINGS" DENY_REGIONS) " " RU "

# ---------------------------------------------------------------------------
# 6. Transactional v0.2.2 -> v0.3.0 -> v0.2.2 update & rollback
# ---------------------------------------------------------------------------
printf '\n--- transactional v0.2.2 -> v0.3.0 -> v0.2.2 migration & rollback ---\n'
p3_root_new
# Build a v0.2.2-shaped release (without v0.3.0 psiphon-check-* scripts) and refresh its SHA256SUMS.
p3_make_release 0.2.2 working
_v22_tar="$P3_RELEASE_DIR/v0.2.2/psiphon-keenetic-0.2.2-aarch64.tar.gz"
_v22_unpack="$ROOT/v22_repack"
mkdir -p "$_v22_unpack"
tar -xzf "$_v22_tar" -C "$_v22_unpack"
rm -f "$_v22_unpack/psiphon-keenetic-0.2.2-aarch64/sbin/psiphon-check-youtube" \
      "$_v22_unpack/psiphon-keenetic-0.2.2-aarch64/sbin/psiphon-check-gemini" \
      "$_v22_unpack/psiphon-keenetic-0.2.2-aarch64/sbin/psiphon-check-custom"
COPYFILE_DISABLE=1 tar -czf "$_v22_tar" -C "$_v22_unpack" "psiphon-keenetic-0.2.2-aarch64"
rm -rf "$_v22_unpack"
_h_tar=$(p3_sha256_file "$P3_RELEASE_DIR/v0.2.2/psiphon-keenetic-0.2.2-aarch64.tar.gz")
_h_ins=$(p3_sha256_file "$P3_RELEASE_DIR/v0.2.2/install.sh")
printf '%s  psiphon-keenetic-0.2.2-aarch64.tar.gz\n%s  install.sh\n' \
    "$_h_tar" "$_h_ins" > "$P3_RELEASE_DIR/v0.2.2/SHA256SUMS"

p3_make_release 0.3.0 working
p3_set_latest 0.3.0

p3_run_install --version 0.2.2
assert_rc "install 0.2.2 baseline exits 0" 0 "$WD_RC"
assert_file_absent "0.2.2 has no psiphon-check-youtube symlink" "$P3_PREFIX/sbin/psiphon-check-youtube"

# Update 0.2.2 -> 0.3.0
p3_run_install --update --version 0.3.0
assert_rc "update 0.2.2 -> 0.3.0 exits 0" 0 "$WD_RC"
assert_eq "current version is 0.3.0" "0.3.0" "$(cat "$P3_CURRENT_FILE")"
assert_file_exists "0.3.0 created psiphon-check-youtube symlink" "$P3_PREFIX/sbin/psiphon-check-youtube"
assert_file_exists "0.3.0 created psiphon-check-gemini symlink" "$P3_PREFIX/sbin/psiphon-check-gemini"
assert_file_exists "0.3.0 created psiphon-check-custom symlink" "$P3_PREFIX/sbin/psiphon-check-custom"
assert_eq "update preserved lite profile" "lite" "$(kv_get "$P3_SETTINGS" WATCHDOG_PROFILE)"
assert_eq "update did not auto-enable CHECK_YOUTUBE" "0" "$(kv_get "$P3_SETTINGS" CHECK_YOUTUBE)"

# Rollback 0.3.0 -> 0.2.2 via installed CLI
p3_run_cli rollback
assert_rc "rollback 0.3.0 -> 0.2.2 exits 0" 0 "$WD_RC"
assert_eq "current version rolled back to 0.2.2" "0.2.2" "$(cat "$P3_CURRENT_FILE")"
assert_file_absent "rollback removed psiphon-check-youtube symlink (no dangling link)" "$P3_PREFIX/sbin/psiphon-check-youtube"
assert_file_absent "rollback removed psiphon-check-gemini symlink (no dangling link)" "$P3_PREFIX/sbin/psiphon-check-gemini"
assert_file_absent "rollback removed psiphon-check-custom symlink (no dangling link)" "$P3_PREFIX/sbin/psiphon-check-custom"
p3_run_cli doctor
assert_rc "doctor passes cleanly after rollback to 0.2.2" 0 "$WD_RC"

finish_tests
