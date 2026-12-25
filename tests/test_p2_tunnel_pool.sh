#!/bin/sh
# shellcheck disable=SC1091  # sourcing tests/lib.sh
# P2-2 Tunnel Pool (TUNNEL_POOL_SIZE > 1) test suite.
#
# Verifies:
# - Default TUNNEL_POOL_SIZE=1 and POOL_PROBE_SAMPLES=0 backward compatibility
# - psiphon-run renders TunnelPoolSize into psiphon.config (default 1 and > 1)
# - config set validation for TUNNEL_POOL_SIZE (1..8) and POOL_PROBE_SAMPLES (0..8)
# - RAM / GOMEMLIMIT technical advisory warnings (non-blocking) in doctor and config set
# - Watchdog 2.0 multi-sample trace probing: unique exit IP count and DENY_REGIONS
#   detection even when only 1 of N pool samples hits a denied country
# - Watchdog 2.0 partial degradation (1 <= active < TUNNEL_POOL_SIZE): stays OK
#   with pool_degraded=1 instead of false rotation when probes pass
# - Watchdog 2.0 active=0 under pool > 1 triggers failure (tunnel-dead)
# - Additive status --json / --kv fields: tunnel.pool_size, tunnel.pool_degraded,
#   tunnel.pool_unique_ips
# - Compatibility with REGION_POOL and multi-instance (per-instance TUNNEL_POOL_SIZE)

set -u

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

setup_pool_case() {
    setup_watchdog_case
    settings_set WATCHDOG_PROFILE lite
    settings_set BULK_TEST_MB 0
    settings_set MAX_ROTATIONS_PER_HOUR 6
    settings_set ROTATE_TIMEOUT_SEC 5
    settings_set TUNNEL_READY_TIMEOUT_SEC 10
    settings_set POST_ROTATE_POLL_SEC 1
    curl_conf_set trace_ip=198.51.100.10
    curl_conf_set trace_loc=DE
}

write_pool_notices() {
    _wpn_count=$1
    _wpn_reg=${2:-DE}
    _wpn_now=$(date +%s)
    _wpn_ts=$(date -u +%Y-%m-%dT%H:%M:%S)
    {
        printf 'psiphon-run: starting GOMEMLIMIT=64MiB GOGC=50 SOCKS=127.0.0.1:10810\n'
        if [ -n "$_wpn_reg" ]; then
            printf '{"data":{"serverRegion":"%s"},"noticeType":"ConnectedServerRegion","timestamp":"%s.000Z"}\n' "$_wpn_reg" "$_wpn_ts"
        fi
        printf '{"data":{"count":%s},"noticeType":"Tunnels","timestamp":"%s.100Z"}\n' "$_wpn_count" "$_wpn_ts"
    } > "$LOG_DIR/client.log"
    {
        printf 'state=running\n'
        printf 'updated=%s\n' "$((_wpn_now - 300))"
        printf 'client_started=%s\n' "$((_wpn_now - 10))"
    } > "$RUN_DIR/supervisor.state"
}

printf '\n--- config rendering: TunnelPoolSize default and custom ---\n'
setup_pool_case
cat > "$PREFIX/sbin/psiphon-tunnel-core" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod 755 "$PREFIX/sbin/psiphon-tunnel-core"

"$TEST_SHELL_BIN" "$PREFIX/sbin/psiphon-run" >/dev/null 2>"$ROOT/run.err"
assert_rc "psiphon-run default exits 0" 0 "$?"
assert_file_contains "default renders TunnelPoolSize: 1" "$PREFIX/etc/psiphon/psiphon.config" '"TunnelPoolSize": 1'

settings_set TUNNEL_POOL_SIZE 4
"$TEST_SHELL_BIN" "$PREFIX/sbin/psiphon-run" >/dev/null 2>"$ROOT/run.err"
assert_rc "psiphon-run with TUNNEL_POOL_SIZE=4 exits 0" 0 "$?"
assert_file_contains "pool=4 renders TunnelPoolSize: 4" "$PREFIX/etc/psiphon/psiphon.config" '"TunnelPoolSize": 4'
python3 -c 'import json,sys; d=json.load(open(sys.argv[1])); assert d["TunnelPoolSize"]==4, d["TunnelPoolSize"]' \
    "$PREFIX/etc/psiphon/psiphon.config"
assert_rc "rendered psiphon.config is valid JSON with TunnelPoolSize==4" 0 "$?"

settings_set TUNNEL_POOL_SIZE 9
"$TEST_SHELL_BIN" "$PREFIX/sbin/psiphon-run" >/dev/null 2>"$ROOT/run.err"
assert_ne "psiphon-run rejects TUNNEL_POOL_SIZE=9" "0" "$?"

printf '\n--- CLI config set, schema, and RAM/GOMEMLIMIT warnings ---\n'
setup_pool_case
printf 'MemTotal:         131072 kB\nMemAvailable:      65536 kB\n' > "$ROOT/meminfo"
export PSIPHON_MEMINFO_FILE="$ROOT/meminfo"

run_cli config schema
assert_rc "config schema exits 0" 0 "$WD_RC"
assert_file_contains "config schema includes TUNNEL_POOL_SIZE" "$ROOT/out" "TUNNEL_POOL_SIZE"
assert_file_contains "config schema includes POOL_PROBE_SAMPLES" "$ROOT/out" "POOL_PROBE_SAMPLES"

run_cli config set TUNNEL_POOL_SIZE 0
assert_ne "config set rejects TUNNEL_POOL_SIZE=0" "0" "$WD_RC"
run_cli config set TUNNEL_POOL_SIZE 9
assert_ne "config set rejects TUNNEL_POOL_SIZE=9" "0" "$WD_RC"
run_cli config set POOL_PROBE_SAMPLES 9
assert_ne "config set rejects POOL_PROBE_SAMPLES=9" "0" "$WD_RC"

run_cli config set TUNNEL_POOL_SIZE 3
assert_rc "config set TUNNEL_POOL_SIZE=3 exits 0 (non-blocking warning)" 0 "$WD_RC"
assert_file_contains "config set warns about GOMEMLIMIT for pool=3" "$ROOT/err" "GOMEMLIMIT"
assert_file_contains "config set warns about 128MB RAM for pool=3" "$ROOT/err" "128"

run_cli config set POOL_PROBE_SAMPLES 2
assert_rc "config set POOL_PROBE_SAMPLES=2 exits 0" 0 "$WD_RC"

run_cli doctor
assert_file_contains "doctor warns about GOMEMLIMIT for TUNNEL_POOL_SIZE=3" "$ROOT/out" "TUNNEL_POOL_SIZE=3"

# Raise GOMEMLIMIT and RAM -> warnings should clear
printf 'MemTotal:         524288 kB\nMemAvailable:     262144 kB\n' > "$ROOT/meminfo"
run_cli config set GOMEMLIMIT 128MiB
assert_rc "config set GOMEMLIMIT 128MiB exits 0" 0 "$WD_RC"
run_cli doctor
assert_file_not_contains "doctor clears TUNNEL_POOL_SIZE warning with 128MiB + 512MB RAM" "$ROOT/out" "TUNNEL_POOL_SIZE=3"
unset PSIPHON_MEMINFO_FILE

printf '\n--- Watchdog 2.0 partial degradation (1 <= active < TUNNEL_POOL_SIZE) ---\n'
setup_pool_case
settings_set TUNNEL_POOL_SIZE 3
write_pool_notices 2 DE
run_watchdog --no-rotate
assert_rc "partial degradation (2/3 active) stays OK when probes pass" 0 "$WD_RC"
assert_eq "state is OK on partial degradation" "OK" "$(kv_get "$STATE_FILE" state)"
assert_eq "pool_degraded=1 recorded in watchdog.state" "1" "$(kv_get "$STATE_FILE" last_pool_degraded)"
assert_eq "no rotation on partial degradation" "0" "$(kv_get "$STATE_FILE" rotation_performed)"

# Full pool healthy clears pool_degraded
write_pool_notices 3 DE
run_watchdog --no-rotate
assert_rc "full pool (3/3 active) exits 0" 0 "$WD_RC"
assert_eq "pool_degraded=0 when full pool active" "0" "$(kv_get "$STATE_FILE" last_pool_degraded)"

# Zero active tunnels under pool > 1 triggers failure
write_pool_notices 0 ""
run_watchdog --no-rotate
assert_rc "active=0 under pool=3 triggers BACKOFF" 1 "$WD_RC"
assert_eq "state is BACKOFF when active=0" "BACKOFF" "$(kv_get "$STATE_FILE" state)"
assert_eq "last_result is tunnel-dead when active=0" "tunnel-dead" "$(kv_get "$STATE_FILE" last_result)"

printf '\n--- Watchdog 2.0 multi-sample trace probing (unique IPs + denied node detection) ---\n'
setup_pool_case
settings_set TUNNEL_POOL_SIZE 3
settings_set POOL_PROBE_SAMPLES 3
write_pool_notices 3 DE

# Wrap mock-curl so 3 trace calls return 3 distinct IPs (DE, DE, NL)
_orig_curl="$ROOT/mockcurl/curl"
mv "$_orig_curl" "$ROOT/mockcurl/curl.real"
cat > "$_orig_curl" <<EOF
#!/bin/sh
case "\$*" in
    *socks5*cdn-cgi/trace*|*cdn-cgi/trace*socks5*)
        _c=\$(cat "$ROOT/trace.cnt" 2>/dev/null || echo 0)
        _c=\$((_c + 1))
        printf '%s\n' "\$_c" > "$ROOT/trace.cnt"
        case "\$_c" in
            1) printf 'trace_ip=198.51.100.11\ntrace_loc=DE\n' >> "$MOCK_CURL_DIR/conf" ;;
            2) printf 'trace_ip=198.51.100.12\ntrace_loc=DE\n' >> "$MOCK_CURL_DIR/conf" ;;
            *) printf 'trace_ip=198.51.100.13\ntrace_loc=NL\n' >> "$MOCK_CURL_DIR/conf" ;;
        esac
        ;;
esac
exec "$ROOT/mockcurl/curl.real" "\$@"
EOF
chmod 755 "$_orig_curl"

run_watchdog --no-rotate
assert_rc "3 healthy pool samples exit 0" 0 "$WD_RC"
assert_eq "trace probed 3 times for POOL_PROBE_SAMPLES=3" "3" "$(cat "$ROOT/trace.cnt")"
assert_eq "last_pool_unique_ips=3 recorded" "3" "$(kv_get "$STATE_FILE" last_pool_unique_ips)"

# Verify additive JSON and KV fields
run_cli status --json
assert_rc "status --json exits 0" 0 "$WD_RC"
python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
assert d["schema_version"] == 1, d["schema_version"]
t = d["tunnel"]
assert t["pool_size"] == 3, t
assert t["pool_degraded"] is False, t
assert t["pool_unique_ips"] == 3, t
' "$ROOT/out"
assert_rc "status --json exposes additive tunnel.pool_size/pool_degraded/pool_unique_ips" 0 "$?"

run_cli status --kv
assert_rc "status --kv exits 0" 0 "$WD_RC"
assert_file_contains "kv emits tunnel.pool_size=3" "$ROOT/out" "tunnel.pool_size=3"
assert_file_contains "kv emits tunnel.pool_degraded=0" "$ROOT/out" "tunnel.pool_degraded=0"
assert_file_contains "kv emits tunnel.pool_unique_ips=3" "$ROOT/out" "tunnel.pool_unique_ips=3"

# Now test: 2nd sample out of 3 exits through denied country RU -> must trigger denied-country!
rm -f "$ROOT/trace.cnt"
cat > "$_orig_curl" <<EOF
#!/bin/sh
case "\$*" in
    *socks5*cdn-cgi/trace*|*cdn-cgi/trace*socks5*)
        _c=\$(cat "$ROOT/trace.cnt" 2>/dev/null || echo 0)
        _c=\$((_c + 1))
        printf '%s\n' "\$_c" > "$ROOT/trace.cnt"
        case "\$_c" in
            1) printf 'trace_ip=198.51.100.21\ntrace_loc=DE\n' >> "$MOCK_CURL_DIR/conf" ;;
            2) printf 'trace_ip=198.51.100.22\ntrace_loc=RU\n' >> "$MOCK_CURL_DIR/conf" ;;
            *) printf 'trace_ip=198.51.100.23\ntrace_loc=NL\n' >> "$MOCK_CURL_DIR/conf" ;;
        esac
        ;;
esac
exec "$ROOT/mockcurl/curl.real" "\$@"
EOF
chmod 755 "$_orig_curl"

run_watchdog --no-rotate
assert_rc "denied node on sample 2/3 triggers BACKOFF" 1 "$WD_RC"
assert_eq "denied node triggers denied-country" "denied-country" "$(kv_get "$STATE_FILE" last_result)"
assert_eq "denied country RU recorded" "RU" "$(kv_get "$STATE_FILE" last_country)"

printf '\n--- Per-instance TUNNEL_POOL_SIZE isolation ---\n'
run_cli instance create fast --socks-port 10830
assert_rc "instance create fast exits 0" 0 "$WD_RC"
run_cli -i fast config set TUNNEL_POOL_SIZE 4
assert_rc "fast instance TUNNEL_POOL_SIZE=4 exits 0" 0 "$WD_RC"
assert_file_contains "fast settings has TUNNEL_POOL_SIZE=4" "$PREFIX/etc/psiphon/instances/fast/settings.conf" "TUNNEL_POOL_SIZE=4"
assert_file_contains "default settings kept TUNNEL_POOL_SIZE=3" "$PREFIX/etc/psiphon/settings.conf" "TUNNEL_POOL_SIZE=3"

printf '\n--- Compatibility with REGION_POOL and service-aware checks ---\n'
setup_pool_case
settings_set TUNNEL_POOL_SIZE 2
settings_set POOL_PROBE_SAMPLES 2
settings_set REGION_POOL "DE NL"
settings_set WATCHDOG_PROFILE youtube
curl_conf_set google_gl=DE
write_pool_notices 2 DE
run_watchdog --no-rotate
assert_rc "TUNNEL_POOL_SIZE=2 + REGION_POOL + youtube profile exits 0" 0 "$WD_RC"
assert_eq "region.state records last_good_region=DE" "DE" "$(kv_get "$STATE_DIR/region.state" last_good_region)"
assert_eq "youtube verdict ok with pool=2" "ok" "$(kv_get "$STATE_FILE" last_youtube_verdict)"

finish_tests
