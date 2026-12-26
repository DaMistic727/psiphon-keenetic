#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # python snippets
# Coverage (P1-1): REGION_POOL, runtime region.state (no flash churn),
# LAST_GOOD_REGION, DENY_REGIONS & AvailableEgressRegions integration, pool
# exhaustion backoff, PROTOCOL_POLICY & DISABLE_TACTICS config rendering, and
# contradiction checks in config set / doctor.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

combined_out() {
    cat "$ROOT/out" "$ROOT/err" 2>/dev/null || true
}

create_root

iso_utc_at() {
    python3 -c "import datetime,sys; print(datetime.datetime.fromtimestamp(int(sys.argv[1]), datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z'))" "$1"
}

run_psiphon_run_capture() {
    # Replace core binary with a stub that dumps rendered psiphon.config and exits 0.
    cat > "$PREFIX/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 0
EOF
    chmod 755 "$PREFIX/sbin/psiphon-tunnel-core"
    PSIPHON_ROOT="$ROOT" /bin/sh "$PREFIX/sbin/psiphon-run" > "$ROOT/run.out" 2> "$ROOT/run.err"
    RUN_RC=$?
}

cfg_json_field() {
    python3 -c '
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
' "$PREFIX/etc/psiphon/psiphon.config" "$1"
}

# ---------------------------------------------------------------------------
# 1. psiphon pool CLI: validation, normalization, contradiction, clear
# ---------------------------------------------------------------------------
printf '\n--- psiphon pool CLI: set, normalize, show, contradiction, clear ---\n'
reset_runtime
settings_set DENY_REGIONS "RU BY"

run_cli pool
assert_rc "pool show (empty) exits 0" 0 "$WD_RC"
assert_contains "pool show reports empty/disabled" "$(cat "$ROOT/out")" "REGION_POOL="

run_cli pool "de, nl fr de"
assert_rc "pool accepts comma/space lowercase and deduplicates" 0 "$WD_RC"
assert_eq "REGION_POOL normalized & deduplicated" "DE NL FR" "$(kv_get "$SETTINGS" REGION_POOL)"
_st_mode="$(python3 -c 'import os,sys; print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$SETTINGS")"
assert_eq "settings.conf stays 600 after pool" "600" "$_st_mode"

run_cli pool "RU BY"
assert_rc "pool rejects all-denied region list" 2 "$WD_RC"
assert_eq "rejected pool leaves settings unchanged" "DE NL FR" "$(kv_get "$SETTINGS" REGION_POOL)"

run_cli pool "INVALID 12"
assert_rc "pool rejects invalid country codes" 2 "$WD_RC"

run_cli pool clear
assert_rc "pool clear exits 0" 0 "$WD_RC"
assert_eq "pool clear empties REGION_POOL" "" "$(kv_get "$SETTINGS" REGION_POOL)"

# config set REGION_POOL + PROTOCOL_POLICY + DISABLE_TACTICS
run_cli config set REGION_POOL "nl,fr"
assert_rc "config set REGION_POOL accepts comma/lowercase" 0 "$WD_RC"
assert_eq "config set REGION_POOL normalized" "NL FR" "$(kv_get "$SETTINGS" REGION_POOL)"
run_cli config set DENY_REGIONS "NL FR"
assert_rc "config set DENY_REGIONS rejecting all REGION_POOL codes fails" 2 "$WD_RC"

run_cli config set REGION_POOL_FALLBACK_AUTO 1
assert_rc "config set REGION_POOL_FALLBACK_AUTO 1 exits 0" 0 "$WD_RC"
run_cli config set REGION_POOL_FALLBACK_AUTO 2
assert_rc "config set REGION_POOL_FALLBACK_AUTO 2 rejected" 2 "$WD_RC"

run_cli config set PROTOCOL_POLICY no-inproxy
assert_rc "config set PROTOCOL_POLICY no-inproxy exits 0" 0 "$WD_RC"
run_cli config set PROTOCOL_POLICY direct-tcp
assert_rc "config set PROTOCOL_POLICY direct-tcp exits 0" 0 "$WD_RC"
run_cli config set PROTOCOL_POLICY bogus
assert_rc "config set PROTOCOL_POLICY bogus rejected" 2 "$WD_RC"

run_cli config set DISABLE_TACTICS 1
assert_rc "config set DISABLE_TACTICS 1 exits 0" 0 "$WD_RC"
run_cli config set DISABLE_TACTICS 9
assert_rc "config set DISABLE_TACTICS 9 rejected" 2 "$WD_RC"

run_cli config schema
assert_rc "config schema includes new P1-1 keys" 0 "$WD_RC"
assert_contains "schema lists REGION_POOL" "$(cat "$ROOT/out")" "REGION_POOL	"
assert_contains "schema lists PROTOCOL_POLICY" "$(cat "$ROOT/out")" "PROTOCOL_POLICY	"
assert_contains "schema lists DISABLE_TACTICS" "$(cat "$ROOT/out")" "DISABLE_TACTICS	"
_bad_cols=$(awk -F "$(printf '\t')" 'NF != 6 { c++ } END { print c + 0 }' "$ROOT/out")
assert_eq "config schema keeps 6 columns" "0" "$_bad_cols"

# ---------------------------------------------------------------------------
# 2. psiphon-run: REGION_POOL selection & PROTOCOL_POLICY JSON rendering
# ---------------------------------------------------------------------------
printf '\n--- psiphon-run: pool selection & PROTOCOL_POLICY/DISABLE_TACTICS JSON ---\n'
reset_runtime
# Default dpi-auto + DISABLE_TACTICS=0: valid JSON, DisableTactics=false, no LimitTunnelProtocols
run_psiphon_run_capture
assert_rc "psiphon-run dpi-auto default exits 0" 0 "$RUN_RC"
assert_eq "dpi-auto DisableTactics is false" "false" "$(cfg_json_field DisableTactics)"
assert_eq "dpi-auto omits LimitTunnelProtocols" "__MISSING__" "$(cfg_json_field LimitTunnelProtocols)"

# PROTOCOL_POLICY=no-inproxy -> DisableTactics=true, LimitTunnelProtocols includes QUIC-OSSH, no INPROXY
settings_set PROTOCOL_POLICY no-inproxy
run_psiphon_run_capture
assert_rc "psiphon-run no-inproxy exits 0" 0 "$RUN_RC"
assert_eq "no-inproxy sets DisableTactics true" "true" "$(cfg_json_field DisableTactics)"
_np_protos="$(cfg_json_field LimitTunnelProtocols)"
assert_contains "no-inproxy includes QUIC-OSSH" "$_np_protos" "QUIC-OSSH"
assert_contains "no-inproxy includes TLS-OSSH" "$_np_protos" "TLS-OSSH"
assert_not_contains "no-inproxy omits INPROXY" "$_np_protos" "INPROXY"

# PROTOCOL_POLICY=direct-tcp -> DisableTactics=true, LimitTunnelProtocols omits QUIC-OSSH & INPROXY
settings_set PROTOCOL_POLICY direct-tcp
run_psiphon_run_capture
assert_rc "psiphon-run direct-tcp exits 0" 0 "$RUN_RC"
assert_eq "direct-tcp sets DisableTactics true" "true" "$(cfg_json_field DisableTactics)"
_dt_protos="$(cfg_json_field LimitTunnelProtocols)"
assert_contains "direct-tcp includes TLS-OSSH" "$_dt_protos" "TLS-OSSH"
assert_not_contains "direct-tcp omits QUIC-OSSH" "$_dt_protos" "QUIC-OSSH"
assert_not_contains "direct-tcp omits INPROXY" "$_dt_protos" "INPROXY"

# dpi-auto + DISABLE_TACTICS=1 -> DisableTactics=true, no LimitTunnelProtocols
settings_set PROTOCOL_POLICY dpi-auto
settings_set DISABLE_TACTICS 1
run_psiphon_run_capture
assert_rc "psiphon-run dpi-auto + DISABLE_TACTICS=1 exits 0" 0 "$RUN_RC"
assert_eq "DISABLE_TACTICS=1 sets DisableTactics true" "true" "$(cfg_json_field DisableTactics)"
assert_eq "dpi-auto + DISABLE_TACTICS=1 omits LimitTunnelProtocols" "__MISSING__" "$(cfg_json_field LimitTunnelProtocols)"

# REGION_POOL selection in psiphon-run (respects region.state active_region, falls back to first non-denied)
settings_set DISABLE_TACTICS 0
settings_set DENY_REGIONS "RU"
settings_set EGRESS_REGION "US"
settings_set REGION_POOL "RU DE NL FR"
rm -f "$STATE_DIR/region.state"
run_psiphon_run_capture
assert_rc "psiphon-run selects first non-denied pool entry" 0 "$RUN_RC"
assert_eq "psiphon-run skipped denied RU and chose DE" "DE" "$(cfg_json_field EgressRegion)"

cat > "$STATE_DIR/region.state" <<'EOF'
active_region=FR
last_good_region=NL
pool_failures=1
pool_exhausted_at=0
EOF
run_psiphon_run_capture
assert_rc "psiphon-run honors active_region from region.state" 0 "$RUN_RC"
assert_eq "psiphon-run rendered active_region FR" "FR" "$(cfg_json_field EgressRegion)"

# Sentinel __AUTO__ requires REGION_POOL_FALLBACK_AUTO=1 (A-19)
settings_set REGION_POOL_FALLBACK_AUTO 0
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=__AUTO__
last_good_region=
pool_failures=3
pool_exhausted_at=0
EOF
run_psiphon_run_capture
assert_rc "psiphon-run ignores __AUTO__ when fallback_auto=0" 0 "$RUN_RC"
assert_eq "psiphon-run chose DE instead of __AUTO__ when fallback_auto=0" "DE" "$(cfg_json_field EgressRegion)"

settings_set REGION_POOL_FALLBACK_AUTO 1
run_psiphon_run_capture
assert_rc "psiphon-run handles __AUTO__ fallback sentinel when fallback_auto=1" 0 "$RUN_RC"
assert_eq "psiphon-run rendered empty EgressRegion for __AUTO__" "" "$(cfg_json_field EgressRegion)"
settings_set REGION_POOL_FALLBACK_AUTO 0

# ---------------------------------------------------------------------------
# 3. Watchdog + REGION_POOL: advance without rewriting settings.conf,
#    last_good_region, AvailableEgressRegions priority, exhaustion -> BACKOFF
# ---------------------------------------------------------------------------
printf '\n--- watchdog REGION_POOL advance, no settings.conf churn, last_good, exhaustion ---\n'
setup_watchdog_case
settings_set WATCHDOG_PROFILE lite
settings_set BULK_TEST_MB 0
settings_set DENY_REGIONS "RU"
settings_set REGION_POOL "DE NL FR"
settings_set REGION_POOL_FALLBACK_AUTO 0
settings_set ROTATE_TIMEOUT_SEC 5
settings_set TUNNEL_READY_TIMEOUT_SEC 5
settings_set POST_ROTATE_POLL_SEC 1

# Snapshot settings.conf bytes before watchdog operations
cp "$SETTINGS" "$ROOT/settings.before"

# First healthy run with active_region=DE records last_good_region=DE
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=DE
last_good_region=
pool_failures=1
pool_exhausted_at=0
EOF
curl_conf_set trace_ip=198.51.100.10
curl_conf_set trace_loc=DE
run_watchdog --no-rotate
assert_rc "healthy watchdog with pool exits 0" 0 "$WD_RC"
assert_eq "last_good_region persisted as DE" "DE" "$(kv_get "$STATE_DIR/region.state" last_good_region)"
assert_eq "pool_failures reset to 0 on OK" "0" "$(kv_get "$STATE_DIR/region.state" pool_failures)"

# Failure triggers rotation: advances active_region DE -> NL without modifying settings.conf
curl_conf_set trace_loc=RU
after_rotate_from_current trace_ip=198.51.100.20 trace_loc=NL
run_watchdog
assert_rc "watchdog rotation with pool succeeds" 0 "$WD_RC"
assert_eq "pool advanced active_region to NL" "NL" "$(kv_get "$STATE_DIR/region.state" active_region)"
assert_eq "last_good_region updated to NL after healthy post-rotation" "NL" "$(kv_get "$STATE_DIR/region.state" last_good_region)"
if cmp -s "$ROOT/settings.before" "$SETTINGS"; then
    pass "settings.conf untouched during automatic pool rotation (no flash churn)"
else
    fail "settings.conf was rewritten during automatic pool rotation!"
fi

# AvailableEgressRegions prioritization: pool is DE NL FR, active=DE, available=[DE, FR] -> skips NL and picks FR
_now=$(date +%s)
_started=$((_now - 200))
_ts_av=$(iso_utc_at $((_started + 5)))
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=2
restarts=0
last_exit=
backoff=5
started=$_started
client_started=$_started
updated=$_started
EOF
cat > "$LOG_DIR/client.log" <<EOF
psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810
{"data":{"regions":["DE","FR","US"]},"noticeType":"AvailableEgressRegions","timestamp":"$_ts_av"}
EOF
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=DE
last_good_region=
pool_failures=0
pool_exhausted_at=0
EOF
curl_conf_reset
curl_conf_set trace_loc=RU
after_rotate_from_current trace_ip=198.51.100.30 trace_loc=FR
run_watchdog
assert_rc "watchdog rotation with AvailableEgressRegions exits 0" 0 "$WD_RC"
assert_eq "pool prioritized available FR over unavailable NL" "FR" "$(kv_get "$STATE_DIR/region.state" active_region)"

# Pool exhaustion without fallback -> BACKOFF without USR1 rotation storm
rm -f "$LOG_DIR/client.log" "$LOG_DIR/client.log.1"
rm -f "$MOCK_SUP_DIR/usr1.count"
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=FR
last_good_region=
pool_failures=3
pool_exhausted_at=0
EOF
curl_conf_reset
curl_conf_set trace_loc=RU
after_rotate_clear
run_watchdog
assert_rc "exhausted pool exits 1 (BACKOFF)" 1 "$WD_RC"
assert_eq "exhausted pool state is BACKOFF" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "exhausted pool result is pool-exhausted" "pool-exhausted" "$(kv_get "$STATE_FILE" last_result)"
_usr1_cnt=0
[ -f "$MOCK_SUP_DIR/usr1.count" ] && _usr1_cnt="$(wc -l < "$MOCK_SUP_DIR/usr1.count" | tr -d ' \t')"
assert_eq "exhausted pool does not fire USR1" "0" "$_usr1_cnt"
assert_eq "exhausted pool resets pool_failures for next backoff cycle" "0" "$(kv_get "$STATE_DIR/region.state" pool_failures)"

# Pool exhaustion WITH REGION_POOL_FALLBACK_AUTO=1 -> tries __AUTO__ once
settings_set REGION_POOL_FALLBACK_AUTO 1
cat > "$STATE_DIR/region.state" <<'EOF'
active_region=FR
last_good_region=
pool_failures=3
pool_exhausted_at=0
EOF
curl_conf_reset
curl_conf_set trace_loc=RU
after_rotate_from_current trace_ip=198.51.100.40 trace_loc=US
run_watchdog
assert_rc "exhausted pool with fallback_auto=1 rotates to __AUTO__" 0 "$WD_RC"
assert_eq "fallback_auto set active_region to __AUTO__" "__AUTO__" "$(kv_get "$STATE_DIR/region.state" active_region)"

# ---------------------------------------------------------------------------
# 4. psiphon region warns when setting a region outside REGION_POOL
# ---------------------------------------------------------------------------
printf '\n--- psiphon region warns if outside REGION_POOL ---\n'
reset_runtime
settings_set REGION_POOL "DE NL"
run_cli region US
assert_rc "psiphon region US exits 0 even outside pool" 0 "$WD_RC"
if combined_out | grep -qiE 'REGION_POOL|pool'; then
    pass "psiphon region warns when country is outside REGION_POOL"
else
    fail "psiphon region did not warn about REGION_POOL"
fi

# ---------------------------------------------------------------------------
# 5. psiphon doctor contradiction checks
# ---------------------------------------------------------------------------
printf '\n--- psiphon doctor contradiction & DPI/RAM warnings ---\n'
reset_runtime
settings_set EGRESS_REGION "RU"
settings_set DENY_REGIONS "RU BY"
settings_set PROTOCOL_POLICY "direct-tcp"
run_cli doctor
assert_contains "doctor warns EGRESS_REGION in DENY_REGIONS" "$(combined_out)" "DENY_REGIONS"
assert_contains "doctor warns non-default PROTOCOL_POLICY" "$(combined_out)" "PROTOCOL_POLICY"

settings_set EGRESS_REGION ""
settings_set REGION_POOL "RU BY"
run_cli doctor
assert_rc "doctor fails when all REGION_POOL codes are in DENY_REGIONS" 1 "$WD_RC"
assert_contains "doctor reports REGION_POOL contradiction" "$(combined_out)" "REGION_POOL"

finish_tests
