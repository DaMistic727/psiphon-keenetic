#!/bin/sh
# shellcheck disable=SC1091  # sourcing test helpers
# shellcheck disable=SC2016  # python snippets
# Coverage (v0.2.0 backend): status --kv parity/safety, config schema/set
# validation/locking/atomic write, autostart command, regions freshness and
# generation, export formats, logs sanitization/live follow, speedtest over
# SOCKS5 only, and diagnostic report local generation with masking.

TESTS_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
. "$TESTS_DIR/lib.sh"

run_cli() {
    "$CLI_BIN" "$@" > "$ROOT/out" 2> "$ROOT/err"
    WD_RC=$?
    return 0
}

setup_running_stack() {
    reset_runtime
    apply_fast_settings
    install_fake_client
    install_mock_supervisor
    seed_net_tcp loopback
    curl_conf_reset
    start_mock_stack
}

seed_fresh_ok_state() {
    _sfok_now=$(date +%s)
    seed_core_state \
        state="${1:-OK}" last_result=ok last_reason=ok \
        last_check="$_sfok_now" last_success="$_sfok_now" \
        last_exit_ip=203.0.113.9 last_country=US \
        last_google_country=US last_google_check=0 \
        slow_fail_count=0 generation="${2:-1}" \
        rotation_performed=0 rotation_suppressed=0 \
        last_rotation_at=0 last_wan_ok="$_sfok_now" updated="$_sfok_now"
}

assert_no_ansi() {
    _ana_desc=$1
    _ana_file=$2
    if LC_ALL=C grep -q "$(printf '\033')" "$_ana_file" 2>/dev/null; then
        fail "$_ana_desc (contains ESC)"
    else
        pass "$_ana_desc"
    fi
}

json_ok() {
    python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "$1" >/dev/null 2>&1
}

printf '\n--- status --kv: same source, safe parsing, stopped/malformed ---\n'
setup_running_stack
seed_fresh_ok_state OK 1
run_cli status --kv
assert_rc "status --kv CONNECTED exits 0" 0 "$WD_RC"
assert_no_ansi "status --kv has no ANSI" "$ROOT/out"
_kv=$(cat "$ROOT/out")
assert_contains "kv state" "$_kv" "state=CONNECTED"
assert_contains "kv service running" "$_kv" "service.running=1"
assert_contains "kv tunnel exit ip" "$_kv" "tunnel.exit_ip=203.0.113.9"
assert_contains "kv tunnel country" "$_kv" "tunnel.country=US"
assert_contains "kv version project field" "$_kv" "version.project="
assert_contains "kv config valid" "$_kv" "config.valid=1"
run_cli status --json
_kv_json=$(cat "$ROOT/out")
if json_ok "$ROOT/out"; then pass "status --json remains valid"; else fail "status --json remains valid"; fi
_py=$(python3 - "$_kv_json" <<'PY'
import json, sys
d = json.loads(sys.argv[1])
print(d["state"], d["tunnel"]["exit_ip"], d["tunnel"]["country"])
PY
)
assert_eq "kv/json parity state+exit+country" "CONNECTED 203.0.113.9 US" "$_py"
run_cli status --json --kv
assert_rc "status rejects --json --kv combination" 2 "$WD_RC"

reset_runtime
apply_fast_settings
seed_net_tcp no
run_cli status --kv
assert_rc "stopped status --kv returns 1" 1 "$WD_RC"
assert_contains "stopped kv state" "$(cat "$ROOT/out")" "state=STOPPED"
assert_contains "stopped kv service not running" "$(cat "$ROOT/out")" "service.running=0"
assert_no_ansi "stopped status --kv no ANSI" "$ROOT/out"

reset_runtime
apply_fast_settings
install_fake_client
install_mock_supervisor
seed_net_tcp loopback
start_mock_stack
cat > "$SETTINGS" <<'EOF'
SOCKS_PORT=notaport
AUTOSTART_ENABLED=maybe
EOF
seed_fresh_ok_state OK 1
run_cli status --kv
assert_rc "malformed settings status --kv exits 0 while supervisor alive" 0 "$WD_RC"
assert_contains "malformed settings config.valid=0" "$(cat "$ROOT/out")" "config.valid=0"
assert_contains "malformed autostart falls back to enabled in kv" "$(cat "$ROOT/out")" "autostart.enabled=1"
run_cli autostart status
assert_contains "malformed autostart status reports enabled=1" "$(cat "$ROOT/out")" "enabled=1"

printf 'EGRESS_REGION=AB\tCD\\EF\n' >> "$SETTINGS"
seed_fresh_ok_state OK 1
run_cli status --kv
assert_rc "status --kv control escaping exits 0 while supervisor alive" 0 "$WD_RC"
assert_contains "kv escapes tab and backslash values" "$(cat "$ROOT/out")" 'region.requested=AB\tCD\\EF'
assert_no_ansi "control-escaped status --kv keeps no raw controls" "$ROOT/out"
run_cli config schema
assert_rc "config schema works with control characters in settings" 0 "$WD_RC"
_csp_bad_rows=$(awk -F "$(printf '\t')" 'NF != 6 { c++ } END { print c + 0 }' "$ROOT/out")
assert_eq "config schema keeps exactly six columns with embedded tabs" "0" "$_csp_bad_rows"

printf '\n--- config schema / set / validation / atomic write ---\n'
reset_runtime
cat > "$SETTINGS" <<'EOF'
# sentinel comment
SOCKS_PORT=10810
HTTP_ENABLED=0
HTTP_PORT=8080
AUTOSTART_ENABLED=1
EOF
chmod 600 "$SETTINGS"
run_cli config schema
assert_rc "config schema exits 0" 0 "$WD_RC"
assert_no_ansi "config schema has no ANSI" "$ROOT/out"
_schema=$(cat "$ROOT/out")
assert_contains "schema has SOCKS_PORT range" "$_schema" "SOCKS_PORT	10810	10810	1..65535	restart-service	1"
assert_contains "schema has AUTOSTART_ENABLED" "$_schema" "AUTOSTART_ENABLED	1	1	0|1	boot-only	1"
assert_contains "schema has WATCHDOG defaults" "$_schema" "CHECK_INTERVAL_SEC	300	300	1..86400	next-check	1"

run_cli config set SOCKS_PORT 10811
assert_rc "config set SOCKS_PORT valid exits 0" 0 "$WD_RC"
assert_contains "config set reports saved" "$(cat "$ROOT/out")" "saved=1"
assert_contains "config set reports effect" "$(cat "$ROOT/out")" "effect=restart-service"
assert_file_contains "config set preserves comments" "$SETTINGS" "# sentinel comment"
assert_eq "config set writes value" "10811" "$(kv_get "$SETTINGS" SOCKS_PORT)"
assert_file_mode "config set keeps mode 600" "$SETTINGS" "-rw-------"

run_cli config set SOCKS_PORT 99999
assert_rc "config set invalid range exits 2" 2 "$WD_RC"
assert_eq "invalid range does not modify file" "10811" "$(kv_get "$SETTINGS" SOCKS_PORT)"

run_cli config set HTTP_ENABLED 1
run_cli config set HTTP_PORT 10811
assert_rc "config set port conflict rejected" 2 "$WD_RC"
assert_contains "port conflict message" "$(cat "$ROOT/err")" "must differ"

run_cli config set LOG_KEEP_KB 999
assert_rc "config set LOG_KEEP > LOG_MAX rejected" 2 "$WD_RC"
run_cli config set LOG_KEEP_KB 0
assert_rc "config set LOG_KEEP 0 rejected" 2 "$WD_RC"

run_cli config set DENY_REGIONS "ru by de"
assert_rc "config set DENY_REGIONS accepts lowercase and normalizes" 0 "$WD_RC"
assert_eq "DENY_REGIONS uppercased" "RU BY DE" "$(kv_get "$SETTINGS" DENY_REGIONS)"

run_cli config set NOT_A_KEY 1
assert_rc "config set unknown key rejected" 2 "$WD_RC"
run_cli config set EGRESS_REGION NL
assert_rc "config set EGRESS_REGION rejected" 2 "$WD_RC"
run_cli config set BULK_TEST_MB 33
assert_rc "config set BULK_TEST_MB out of range rejected" 2 "$WD_RC"

printf '\n--- DENY_REGIONS clear / empty value ---\n'
reset_runtime
run_cli config set DENY_REGIONS "RU BY"
assert_rc "config set DENY_REGIONS accepts codes" 0 "$WD_RC"
run_cli config set DENY_REGIONS
assert_rc "config set DENY_REGIONS missing value rejected" 2 "$WD_RC"
assert_eq "DENY_REGIONS unchanged without value" "RU BY" "$(kv_get "$SETTINGS" DENY_REGIONS)"
run_cli config set SOCKS_PORT ""
assert_rc "empty value rejected for numeric setting" 2 "$WD_RC"
run_cli config set DENY_REGIONS ""
assert_rc "config set DENY_REGIONS empty clears list" 0 "$WD_RC"
assert_eq "DENY_REGIONS empty stored" "" "$(kv_get "$SETTINGS" DENY_REGIONS)"
if grep -F -x -q 'DENY_REGIONS=' "$SETTINGS"; then
    pass "DENY_REGIONS empty written as key="
else
    fail "DENY_REGIONS empty written as key="
fi
run_cli status --kv
assert_contains "empty DENY_REGIONS keeps config valid" "$(cat "$ROOT/out")" "config.valid=1"
run_cli config set DENY_REGIONS "de nl"
assert_rc "DENY_REGIONS can be set again after clear" 0 "$WD_RC"
assert_eq "DENY_REGIONS normalized after clear" "DE NL" "$(kv_get "$SETTINGS" DENY_REGIONS)"

printf '\n--- numeric validation hardening ---\n'
reset_runtime
_nt_long=999999999999999999999999999999999999999
cp "$SETTINGS" "$ROOT/settings.num.before"
_nt_corrupt=0
for _nt_field in \
    SOCKS_PORT HTTP_PORT SSH_CHANNEL_WINDOW \
    CHECK_INTERVAL_SEC RETRY_INTERVAL_SEC STARTUP_GRACE_SEC \
    FAIL_THRESHOLD MIN_THROUGHPUT_KBPS ROTATE_TIMEOUT_SEC \
    TUNNEL_READY_TIMEOUT_SEC POST_ROTATE_POLL_SEC LOG_MAX_KB LOG_KEEP_KB \
    GOOGLE_CHECK_INTERVAL_SEC MAX_ROTATIONS_PER_HOUR BULK_TEST_MB
do
    for _nt_val in 00 08 09 010 "$_nt_long"; do
        run_cli config set "$_nt_field" "$_nt_val"
        assert_rc "config set $_nt_field rejects invalid numeric $_nt_val" 2 "$WD_RC"
        if ! cmp -s "$SETTINGS" "$ROOT/settings.num.before"; then _nt_corrupt=1; fi
    done
    case "$_nt_field" in
        GOOGLE_CHECK_INTERVAL_SEC|MAX_ROTATIONS_PER_HOUR|BULK_TEST_MB|MIN_THROUGHPUT_KBPS) ;;
        *)
            run_cli config set "$_nt_field" 0
            assert_rc "config set $_nt_field rejects zero" 2 "$WD_RC"
            if ! cmp -s "$SETTINGS" "$ROOT/settings.num.before"; then _nt_corrupt=1; fi
            ;;
    esac
done
for _nt_gm in 00MiB 08MiB 09GiB 010 "$_nt_long"B; do
    run_cli config set GOMEMLIMIT "$_nt_gm"
    assert_rc "config set GOMEMLIMIT rejects invalid numeric $_nt_gm" 2 "$WD_RC"
done
if [ "$_nt_corrupt" = 0 ]; then
    pass "invalid numeric config set leaves settings unchanged"
else
    fail "invalid numeric config set modified settings"
fi
run_cli config set BULK_TEST_MB 0
assert_rc "config set BULK_TEST_MB accepts canonical zero" 0 "$WD_RC"
assert_eq "BULK_TEST_MB zero persisted" "0" "$(kv_get "$SETTINGS" BULK_TEST_MB)"
run_cli config set GOOGLE_CHECK_INTERVAL_SEC 0
assert_rc "config set GOOGLE_CHECK_INTERVAL_SEC accepts canonical zero" 0 "$WD_RC"
run_cli config set MAX_ROTATIONS_PER_HOUR 0
assert_rc "config set MAX_ROTATIONS_PER_HOUR accepts canonical zero" 0 "$WD_RC"
run_cli config set GOMEMLIMIT 64MiB
assert_rc "config set GOMEMLIMIT canonical value accepted" 0 "$WD_RC"
run_cli config set GOMEMLIMIT off
assert_rc "config set GOMEMLIMIT off accepted" 0 "$WD_RC"

printf '\n--- autostart command ---\n'
reset_runtime
run_cli autostart status
assert_contains "autostart default enabled" "$(cat "$ROOT/out")" "enabled=1"
assert_contains "autostart mechanism reported" "$(cat "$ROOT/out")" "mechanism=entware-rc.unslung"
run_cli autostart off
assert_rc "autostart off exits 0" 0 "$WD_RC"
assert_eq "autostart off persists 0" "0" "$(kv_get "$SETTINGS" AUTOSTART_ENABLED)"
run_cli autostart status
assert_contains "autostart off reported" "$(cat "$ROOT/out")" "enabled=0"
# Missing key in an old configuration must keep prior behavior (enabled).
cat > "$SETTINGS" <<'EOF'
SOCKS_PORT=10810
WATCHDOG_ENABLED=1
EOF
run_cli autostart status
assert_contains "old config without AUTOSTART stays enabled" "$(cat "$ROOT/out")" "enabled=1"

# Boot-time (rc.unslung sourced) start is skipped when autostart=0, while a
# manual direct init invocation still attempts to start.
reset_runtime
run_cli autostart off
_boot_log="$ROOT/boot.log"
# Simulate Entware rc.unslung sourcing S99psiphon with ACTION=start and $0=rc.unslung.
"$TEST_SHELL_BIN" -c 'i=$1; set -- start ""; . "$i"' rc.unslung "$INIT_BIN" > "$_boot_log" 2>&1
_boot_rc=$?
assert_eq "boot-sourced start with autostart=0 returns cleanly" "0" "$_boot_rc"
assert_file_absent "boot-sourced disabled start creates no supervisor.pid" "$RUN_DIR/supervisor.pid"
if grep -F -q 'missing executable' "$_boot_log"; then
    fail "boot-sourced disabled start skipped before start logic"
else
    pass "boot-sourced disabled start skipped before start logic"
fi
# Direct manual start must not be blocked by the autostart guard; with no
# tunnel-core binary installed it reaches the manual start validation error.
"$TEST_SHELL_BIN" "$INIT_BIN" start > "$ROOT/manual.out" 2>&1
_manual_rc=$?
if [ "$_manual_rc" = 0 ] && grep -F -q 'started' "$ROOT/manual.out"; then
    pass "manual init start works when autostart=0"
else
    fail "manual init start not working (rc=$_manual_rc: $(head -n 1 "$ROOT/manual.out"))"
fi
_init_out=$("$TEST_SHELL_BIN" "$INIT_BIN" status 2>&1 || true)
assert_contains "init status usable with autostart=0" "$_init_out" "running"
"$TEST_SHELL_BIN" "$INIT_BIN" stop >/dev/null 2>&1 || true
assert_eq "autostart setting still 0 after manual start" "0" "$(kv_get "$SETTINGS" AUTOSTART_ENABLED)"

printf '\n--- regions freshness and generation ---\n'
reset_runtime
_now_iso=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || printf '2026-12-22T00:00:00Z')
_now_epoch=$(date +%s)
mkdir -p "$RUN_DIR"
printf '3\n' > "$RUN_DIR/generation"
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=3
restarts=0
last_exit=
backoff=0
started=$((_now_epoch - 60))
client_started=$((_now_epoch - 30))
updated=$_now_epoch
EOF
printf '%s\n' "{\"noticeType\":\"AvailableEgressRegions\",\"timestamp\":\"$_now_iso\",\"data\":{\"regions\":[\"DE\",\"NL\",\"US\",\"bad\",\"XX1\"]}}" > "$LOG_DIR/client.log"
run_cli regions
assert_rc "regions exits 0" 0 "$WD_RC"
_reg_out=$(cat "$ROOT/out")
assert_contains "fresh regions confirmed" "$_reg_out" "confirmed=1"
assert_contains "fresh regions generation matches" "$_reg_out" "generation=3"
assert_contains "fresh regions stale=0" "$_reg_out" "stale=0"
assert_contains "fresh regions validated list" "$_reg_out" "regions=DE NL US"
if printf '%s\n' "$_reg_out" | grep -F -q "bad"; then fail "regions filters invalid codes"; else pass "regions filters invalid codes"; fi

# Old notice from prior generation -> stale, applicability must be rejected.
cat > "$RUN_DIR/supervisor.state" <<EOF
state=running
generation=3
restarts=0
last_exit=
backoff=0
started=$((_now_epoch - 10))
client_started=$((_now_epoch + 50))
updated=$_now_epoch
EOF
run_cli regions
assert_contains "notice older than current client is stale" "$(cat "$ROOT/out")" "stale=1"
assert_contains "stale regions do not report current generation" "$(cat "$ROOT/out")" "generation=0"

rm -f "$LOG_DIR/client.log"
run_cli regions
assert_contains "missing notice is unconfirmed" "$(cat "$ROOT/out")" "confirmed=0"
assert_contains "missing notice stale=1" "$(cat "$ROOT/out")" "stale=1"

printf '\n--- export configuration ---\n'
reset_runtime
cat > "$SETTINGS" <<'EOF'
EGRESS_REGION=""
DEVICE_REGION=""
SOCKS_PORT=10810
HTTP_ENABLED=0
HTTP_PORT=8080
SSH_CHANNEL_WINDOW=32
GOMEMLIMIT="64MiB"
WATCHDOG_ENABLED=1
WATCHDOG_MODE=daemon
AUTOSTART_ENABLED=1
EOF
run_cli export socks5
assert_eq "export socks5 URI" "socks5://127.0.0.1:10810" "$(cat "$ROOT/out")"
run_cli export http
assert_rc "export http disabled errors" 1 "$WD_RC"
run_cli export sing-box
if json_ok "$ROOT/out"; then pass "export sing-box valid JSON"; else fail "export sing-box valid JSON"; fi
assert_contains "sing-box socks outbound present" "$(cat "$ROOT/out")" '"type": "socks"'
assert_contains "sing-box no http outbound when disabled" "$(cat "$ROOT/out")" '"server_port": 10810'
if grep -F -q 'psiphon-http' "$ROOT/out"; then fail "sing-box omits disabled HTTP"; else pass "sing-box omits disabled HTTP"; fi
run_cli export xray
if json_ok "$ROOT/out"; then pass "export xray valid JSON"; else fail "export xray valid JSON"; fi
assert_no_ansi "export xray has no ANSI" "$ROOT/out"
awk '{ if ($0 == "HTTP_ENABLED=0") print "HTTP_ENABLED=1"; else print }' "$SETTINGS" > "$SETTINGS.tmp" && mv "$SETTINGS.tmp" "$SETTINGS"
run_cli export http
assert_eq "export http URI when enabled" "http://127.0.0.1:8080" "$(cat "$ROOT/out")"
run_cli export sing-box
assert_contains "sing-box includes HTTP when enabled" "$(cat "$ROOT/out")" 'psiphon-http'
if json_ok "$ROOT/out"; then pass "sing-box with HTTP valid JSON"; else fail "sing-box with HTTP valid JSON"; fi
run_cli export xray
assert_contains "xray includes HTTP when enabled" "$(cat "$ROOT/out")" 'psiphon-http'
if json_ok "$ROOT/out"; then pass "xray with HTTP valid JSON"; else fail "xray with HTTP valid JSON"; fi

printf '\n--- logs sanitization and follow ---\n'
reset_runtime
mkdir -p "$LOG_DIR"
printf '\033[31mred\033[0m plain\007 line\n' > "$LOG_DIR/client.log"
printf 'watchdog plain\n' > "$LOG_DIR/watchdog.log"
run_cli logs 10
assert_rc "logs legacy invocation still exits 0" 0 "$WD_RC"
assert_contains "logs prints client header" "$(cat "$ROOT/out")" "client.log (last 10 lines)"
assert_contains "logs prints sanitized text" "$(cat "$ROOT/out")" "red plain line"
assert_no_ansi "logs output strips ANSI" "$ROOT/out"
if grep -F -q 'plain line' "$ROOT/out"; then pass "logs sanitized line present"; else fail "logs sanitized line present"; fi
for _lg_bad in 00 08 09 010 "$_nt_long"; do
    run_cli logs --follow client "$_lg_bad"
    assert_rc "logs --follow rejects invalid count $_lg_bad" 2 "$WD_RC"
done
run_cli logs 08
assert_rc "logs rejects legacy leading-zero count" 2 "$WD_RC"

# --follow: initial tail + appended line + truncation handling.
_follow_out="$ROOT/follow.out"
"$CLI_BIN" logs --follow client 2 > "$_follow_out" 2>/dev/null &
_follow_pid=$!
track_pid "$_follow_pid"
sleep 1.2
printf 'appended line\n' >> "$LOG_DIR/client.log"
sleep 1.2
kill -TERM "$_follow_pid" 2>/dev/null || true
wait "$_follow_pid" 2>/dev/null || true
if grep -F -q 'appended line' "$_follow_out"; then
    pass "logs --follow streams appended lines"
else
    fail "logs --follow streams appended lines: $(tr '\n' '|' < "$_follow_out")"
fi
# Truncation/rotation in place: after truncate, new content must be shown.
: > "$LOG_DIR/client.log"
_follow_out2="$ROOT/follow2.out"
"$CLI_BIN" logs --follow client 0 > "$_follow_out2" 2>/dev/null &
_follow_pid=$!
track_pid "$_follow_pid"
printf 'before rotate\n' >> "$LOG_DIR/client.log"
sleep 1.2
printf 'after truncate\n' > "$LOG_DIR/client.log"
sleep 1.2
kill -TERM "$_follow_pid" 2>/dev/null || true
wait "$_follow_pid" 2>/dev/null || true
if grep -F -q 'after truncate' "$_follow_out2"; then
    pass "logs --follow handles in-place truncation"
else
    fail "logs --follow handles in-place truncation: $(tr '\n' '|' < "$_follow_out2")"
fi
_follow_left=""
for _flf in "$ROOT/tmp"/psiphon-logs-follow.*; do
    if [ -e "$_flf" ]; then
        _follow_left="$_follow_left $_flf"
    fi
done
assert_eq "logs --follow cleans its temporary directory" "" "$_follow_left"

printf '\n--- speedtest over local SOCKS5 only ---\n'
setup_running_stack
seed_fresh_ok_state OK 1
cat > "$ROOT/mockcurl/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$MOCK_CURL_DIR/speedtest.log"
_fmt=""
_out=""
_has_socks=0
for arg in "$@"; do
    case "$arg" in
        *--socks5-hostname*) _has_socks=1 ;;
        socks5-hostname) ;;
        127.0.0.1:10810) _has_socks=1 ;;
        *speed.cloudflare.com*) _out="url" ;;
    esac
done
# The real invocation passes --socks5-hostname and its value separately.
case " $* " in
    *" --socks5-hostname 127.0.0.1:10810 "*) _has_socks=1 ;;
esac
if [ "$_has_socks" != 1 ]; then
    printf 'direct call forbidden\n' >&2
    exit 97
fi
_prev=""
for arg in "$@"; do
    if [ "$_prev" = "--socks5-hostname" ] && [ "$arg" != "127.0.0.1:10810" ]; then
        printf 'wrong socks target\n' >&2
        exit 97
    fi
    _prev=$arg
done
case " $* " in
    *"bytes=0"*) printf '200 0.142000' ;;
    *"bytes=1048576"*) printf '200 1048576 0.200000 1.400000' ;;
    *) printf '200 100 0.1 0.2' ;;
esac
exit 0
EOF
chmod 755 "$ROOT/mockcurl/curl"
: > "$MOCK_CURL_DIR/speedtest.log"
run_cli speedtest --size 1
assert_rc "speedtest 1 MiB exits 0" 0 "$WD_RC"
assert_contains "speedtest result uses HTTPS TTFB label" "$(cat "$ROOT/out")" "HTTPS TTFB"
assert_contains "speedtest reports median latency" "$(cat "$ROOT/out")" "142 ms (median of 3)"
assert_contains "speedtest reports completed" "$(cat "$ROOT/out")" "Completed"
if grep -F -q -- '--socks5-hostname 127.0.0.1:10810' "$MOCK_CURL_DIR/speedtest.log"; then
    pass "speedtest always uses local SOCKS5"
else
    fail "speedtest missing --socks5-hostname: $(head -n 1 "$MOCK_CURL_DIR/speedtest.log")"
fi
if grep -F -q 'bytes=1048576' "$MOCK_CURL_DIR/speedtest.log"; then
    pass "speedtest requests selected download size"
else
    fail "speedtest did not request selected size"
fi
run_cli speedtest --size 1 --json
assert_rc "speedtest --json exits 0" 0 "$WD_RC"
if json_ok "$ROOT/out"; then pass "speedtest --json valid JSON"; else fail "speedtest --json valid JSON"; fi
assert_no_ansi "speedtest --json has no ANSI" "$ROOT/out"
assert_contains "speedtest --json ok true" "$(cat "$ROOT/out")" '"ok":true'
assert_contains "speedtest --json latency" "$(cat "$ROOT/out")" '"latency_ms_median":142'

_json_bad=$(printf 'bad\n"quote"\\\033[31m')
run_cli speedtest --json "$_json_bad"
assert_rc "speedtest --json unknown argument exits 2" 2 "$WD_RC"
if json_ok "$ROOT/out"; then pass "speedtest --json error is valid JSON"; else fail "speedtest --json error is valid JSON: $(cat "$ROOT/out")"; fi
assert_no_ansi "speedtest --json error has no ANSI" "$ROOT/out"

: > "$MOCK_CURL_DIR/speedtest.log"
for _st_bad in 0 00 08 09 010 "$_nt_long" 33; do
    run_cli speedtest --size "$_st_bad"
    assert_rc "speedtest rejects invalid --size $_st_bad" 2 "$WD_RC"
done
run_cli speedtest --size=08
assert_rc "speedtest rejects --size=08" 2 "$WD_RC"
if [ -s "$MOCK_CURL_DIR/speedtest.log" ]; then
    fail "invalid speedtest sizes make no curl call"
else
    pass "invalid speedtest sizes make no curl call"
fi

cat > "$ROOT/mockcurl/curl" <<'EOF'
#!/bin/sh
printf '%s\n' "$$" > "$MOCK_CURL_DIR/slow.pid"
exec sleep 30
EOF
chmod 755 "$ROOT/mockcurl/curl"
rm -f "$MOCK_CURL_DIR/slow.pid"
"$CLI_BIN" speedtest --size 1 > "$ROOT/slow.out" 2> "$ROOT/slow.err" &
_speed_pid=$!
track_pid "$_speed_pid"
wait_for_file "$MOCK_CURL_DIR/slow.pid" 50
if [ -r "$MOCK_CURL_DIR/slow.pid" ]; then
    _slow_curl_pid=$(tr -d ' \t\r\n' < "$MOCK_CURL_DIR/slow.pid")
else
    _slow_curl_pid=""
fi
kill -TERM "$_speed_pid" 2>/dev/null || true
wait "$_speed_pid" 2>/dev/null
_speed_rc=$?
assert_eq "speedtest SIGTERM exits 143" 143 "$_speed_rc"
if [ -n "$_slow_curl_pid" ] && wait_pid_gone "$_slow_curl_pid" 30; then
    pass "speedtest SIGTERM terminates in-flight curl"
else
    fail "speedtest SIGTERM terminates in-flight curl (pid=$_slow_curl_pid)"
fi
_speed_tmp_left=""
for _st_left in "$ROOT/tmp"/psiphon-speedtest.*; do
    if [ -e "$_st_left" ]; then
        _speed_tmp_left="$_speed_tmp_left $_st_left"
    fi
done
assert_eq "speedtest SIGTERM cleans its temporary directory" "" "$_speed_tmp_left"

reset_runtime
apply_fast_settings
seed_net_tcp no
: > "$MOCK_CURL_DIR/speedtest.log"
run_cli speedtest --size 1
assert_rc "speedtest refuses when not connected" 1 "$WD_RC"
assert_contains "speedtest refusal reason" "$(cat "$ROOT/err")" "requires a connected verified tunnel"
if [ -s "$MOCK_CURL_DIR/speedtest.log" ]; then fail "speedtest refused without curl call"; else pass "speedtest refused without curl call"; fi

printf '\n--- diagnostic report masking / local-only ---\n'
setup_running_stack
seed_fresh_ok_state OK 1
cat > "$LOG_DIR/client.log" <<'EOF'
normal line 203.0.113.9
loopback 127.0.0.1 stays
mac aa:bb:cc:dd:ee:ff
{"noticeType":"ClientAddress","address":"203.0.113.9:5555"}
token=supersecret123 url=https://example.test/?token=abc&x=1
{"noticeType":"Event","accessToken":"jsontokensecret","nested":{"password": "jsonpasssecret","note":"keep"}}
Authorization: Bearer verysecret
EOF
_rpt_out="$ROOT/report/diag.txt"
run_cli report --output "$_rpt_out"
assert_rc "report exits 0" 0 "$WD_RC"
if [ -f "$_rpt_out" ]; then pass "report file created"; else fail "report file created"; fi
assert_file_mode "report file mode 600" "$_rpt_out" "-rw-------"
assert_file_contains "report header local-only" "$_rpt_out" "Generated locally; not uploaded"
assert_file_contains "report masks public IP" "$_rpt_out" "203.0.*.*"
assert_file_contains "report preserves loopback" "$_rpt_out" "127.0.0.1"
assert_file_contains "report masks MAC" "$_rpt_out" "xx:xx:xx:xx:xx:xx"
if grep -F -q '203.0.113.9' "$_rpt_out"; then fail "report hides raw public IP"; else pass "report hides raw public IP"; fi
if grep -F -q 'aa:bb:cc:dd:ee:ff' "$_rpt_out"; then fail "report hides raw MAC"; else pass "report hides raw MAC"; fi
if grep -F -q 'ClientAddress' "$_rpt_out"; then fail "report drops ClientAddress lines"; else pass "report drops ClientAddress lines"; fi
if grep -F -q 'supersecret123' "$_rpt_out" || grep -F -q 'verysecret' "$_rpt_out"; then
    fail "report masks tokens/authorization"
else
    pass "report masks tokens/authorization"
fi
if grep -F -q 'jsontokensecret' "$_rpt_out" || grep -F -q 'jsonpasssecret' "$_rpt_out"; then
    fail "report masks quoted JSON token/password values"
else
    pass "report masks quoted JSON token/password values"
fi
assert_file_contains "report keeps non-secret fields on masked JSON lines" "$_rpt_out" '"note":"keep"'
assert_no_ansi "report contains no ESC sequences" "$_rpt_out"
run_cli report --output "$_rpt_out"
assert_rc "report refuses existing output without --force" 1 "$WD_RC"
run_cli report --output "$_rpt_out" --force
assert_rc "report overwrites with --force" 0 "$WD_RC"
run_cli report --output "$ROOT/report"
assert_rc "report refuses directory output" 1 "$WD_RC"
ln -s "$ROOT/report/dangling-target" "$ROOT/report/link.txt"
run_cli report --output "$ROOT/report/link.txt"
assert_rc "report refuses existing symlink without --force" 1 "$WD_RC"
if [ ! -e "$ROOT/report/dangling-target" ] && [ -L "$ROOT/report/link.txt" ]; then
    pass "report symlink refusal does not overwrite its target"
else
    fail "report symlink refusal does not overwrite its target"
fi

printf '\n--- deterministic report publication TOCTOU ---\n'
_rep_wrap="$ROOT/reportwrap"
mkdir -p "$_rep_wrap"
_rep_mktemp=$(command -v mktemp)
cat > "$_rep_wrap/mktemp" <<EOF
#!/bin/sh
case "\$*" in
    *report-toctou*)
        if [ -n "\${REPORT_TOCTOU_READY:-}" ]; then
            : > "\$REPORT_TOCTOU_READY"
            while [ ! -e "\$REPORT_TOCTOU_GO" ]; do sleep 0.05; done
        fi
        ;;
esac
exec "$_rep_mktemp" "\$@"
EOF
chmod 755 "$_rep_wrap/mktemp"
_rep_tdir="$ROOT/report-toctou"
mkdir -p "$_rep_tdir"
_rep_protected="$_rep_tdir/protected"
mkdir -p "$_rep_protected"
printf 'sentinel\n' > "$_rep_protected/sentinel.txt"

start_rep_toctou() {
    _srt_force=$1
    _srt_dest=$2
    rm -f "$ROOT/report-ready" "$ROOT/report-go"
    if [ "$_srt_force" = 1 ]; then
        REPORT_TOCTOU_READY="$ROOT/report-ready" REPORT_TOCTOU_GO="$ROOT/report-go" \
            PATH="$_rep_wrap:$PATH" "$CLI_BIN" report --output "$_srt_dest" --force \
            > "$ROOT/toctou.out" 2> "$ROOT/toctou.err" &
    else
        REPORT_TOCTOU_READY="$ROOT/report-ready" REPORT_TOCTOU_GO="$ROOT/report-go" \
            PATH="$_rep_wrap:$PATH" "$CLI_BIN" report --output "$_srt_dest" \
            > "$ROOT/toctou.out" 2> "$ROOT/toctou.err" &
    fi
    REP_TOCTOU_PID=$!
    track_pid "$REP_TOCTOU_PID"
    wait_for_file "$ROOT/report-ready" 100
}

finish_rep_toctou() {
    : > "$ROOT/report-go"
    wait "$REP_TOCTOU_PID" 2>/dev/null
    REP_TOCTOU_RC=$?
}

rep_protected_only_sentinel() {
    for _rps in "$_rep_protected"/* "$_rep_protected"/.[!.]* "$_rep_protected"/..?*; do
        if [ -e "$_rps" ] || [ -L "$_rps" ]; then
            case "${_rps##*/}" in
                sentinel.txt) ;;
                *) return 1 ;;
            esac
        fi
    done
    [ -f "$_rep_protected/sentinel.txt" ]
}

# --force: destination swapped from regular file to directory after precheck.
_dst="$_rep_tdir/report-toctou-force-dir.txt"
printf 'old\n' > "$_dst"
start_rep_toctou 1 "$_dst"
rm -f "$_dst"
mkdir "$_dst"
finish_rep_toctou
assert_rc "report --force refuses directory swapped after precheck" 1 "$REP_TOCTOU_RC"
if [ -d "$_dst" ] && [ -z "$(ls -A "$_dst" 2>/dev/null)" ]; then
    pass "report --force directory swap leaves no nested report"
else
    fail "report --force directory swap leaves no nested report"
fi

# --force: destination swapped to symlink-to-directory after precheck.
_dst="$_rep_tdir/report-toctou-force-link.txt"
printf 'old\n' > "$_dst"
start_rep_toctou 1 "$_dst"
rm -f "$_dst"
ln -s "$_rep_protected" "$_dst"
finish_rep_toctou
assert_rc "report --force replaces directory-symlink swapped after precheck" 0 "$REP_TOCTOU_RC"
if [ -f "$_dst" ] && [ ! -L "$_dst" ]; then
    pass "report --force publishes exact requested path over directory-symlink"
else
    fail "report --force publishes exact requested path over directory-symlink"
fi
assert_file_mode "report --force symlink race keeps mode 600" "$_dst" "-rw-------"
if rep_protected_only_sentinel; then
    pass "report --force symlink race never follows target directory"
else
    fail "report --force symlink race never follows target directory"
fi

# no --force: destination swapped from absent to directory after precheck.
_dst="$_rep_tdir/report-toctou-noforce-dir.txt"
rm -rf "$_dst"
start_rep_toctou 0 "$_dst"
mkdir "$_dst"
finish_rep_toctou
assert_rc "report without --force refuses directory swapped after precheck" 1 "$REP_TOCTOU_RC"
if [ -d "$_dst" ] && [ -z "$(ls -A "$_dst" 2>/dev/null)" ]; then
    pass "report no-force directory swap leaves no nested report"
else
    fail "report no-force directory swap leaves no nested report"
fi

# no --force: destination swapped from absent to symlink-to-directory.
_dst="$_rep_tdir/report-toctou-noforce-link.txt"
rm -rf "$_dst"
start_rep_toctou 0 "$_dst"
ln -s "$_rep_protected" "$_dst"
finish_rep_toctou
assert_rc "report without --force refuses directory-symlink swapped after precheck" 1 "$REP_TOCTOU_RC"
if [ -L "$_dst" ] && rep_protected_only_sentinel; then
    pass "report no-force symlink race keeps symlink and target untouched"
else
    fail "report no-force symlink race keeps symlink and target untouched"
fi
_rep_left=""
for _rlf in "$_rep_tdir"/report-toctou-*.txt.tmp.*; do
    if [ -e "$_rlf" ] || [ -L "$_rlf" ]; then
        _rep_left="$_rep_left $_rlf"
    fi
done
assert_eq "report TOCTOU cases leave no temporary files" "" "$_rep_left"

printf '\n--- report publication fail-closed fallback guarantees ---\n'
# Without `link`, a failing `ln -T` must not fall back to plain ln.
_rep_nolink="$ROOT/report-nolink"
mkdir -p "$_rep_nolink"
cat > "$_rep_nolink/ln" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >> "$REPORT_LN_LOG"
exit 1
EOF
chmod 755 "$_rep_nolink/ln"
_rep_lsrc="$ROOT/report-link-src"
_rep_ldst="$ROOT/report-link-dst"
printf 'link-src\n' > "$_rep_lsrc"
rm -f "$_rep_ldst" "$ROOT/report-ln.log"
_rep_lrc=0
PATH="$_rep_nolink" REPORT_LN_LOG="$ROOT/report-ln.log" \
    "$TEST_SHELL_BIN" -c '. "$1"; report_publish_link "$2" "$3"' \
    _ "$REPO_DIR/lib/report.sh" "$_rep_lsrc" "$_rep_ldst" >/dev/null 2>&1 || _rep_lrc=$?
assert_eq "report_publish_link fails closed without link or ln -T" "1" "$_rep_lrc"
if [ ! -e "$_rep_ldst" ] && [ ! -L "$_rep_ldst" ]; then
    pass "report_publish_link fail-closed leaves destination absent"
else
    fail "report_publish_link fail-closed leaves destination absent"
fi
_rep_ln_calls=$(wc -l < "$ROOT/report-ln.log" 2>/dev/null | tr -d ' ')
assert_eq "report_publish_link invokes ln only once" "1" "$_rep_ln_calls"
assert_file_contains "report_publish_link only attempts ln -T" "$ROOT/report-ln.log" "-T $_rep_lsrc $_rep_ldst"
if grep -F -x -q "$_rep_lsrc $_rep_ldst" "$ROOT/report-ln.log" 2>/dev/null; then
    fail "report_publish_link never falls back to plain ln"
else
    pass "report_publish_link never falls back to plain ln"
fi

# Simulated BSD mv: rejects -T, optionally fails -h, or simulates the
# destination-directory race while "supporting" -h.
_rep_mvwrap="$ROOT/report-mvwrap"
mkdir -p "$_rep_mvwrap"
_rep_real_mv=$(command -v mv)
_rep_real_rm=$(command -v rm)
_rep_real_mkdir=$(command -v mkdir)
cat > "$_rep_mvwrap/mv" <<EOF
#!/bin/sh
printf '%s\n' "\$*" >> "\$REPORT_MV_LOG"
case "\$1:\$2" in
    -f:-T)
        printf 'mv: illegal option -- T\n' >&2
        exit 64
        ;;
    -f:-h)
        if [ "\${REPORT_MV_RACE_DIR:-0}" = 1 ]; then
            "$_rep_real_rm" -rf "\$4" 2>/dev/null || true
            "$_rep_real_mkdir" "\$4" || exit 1
            "$_rep_real_mv" "\$3" "\$4/" || exit 1
            exit 0
        fi
        exit 1
        ;;
    *)
        printf 'UNSAFE %s\n' "\$*" >> "\$REPORT_MV_LOG"
        exit 99
        ;;
esac
EOF
chmod 755 "$_rep_mvwrap/mv"
_rep_msrc="$ROOT/report-mv-src"
_rep_mdst="$ROOT/report-mv-dst"
printf 'mv-src\n' > "$_rep_msrc"
rm -f "$_rep_mdst" "$ROOT/report-mv.log"
_rep_mrc=0
PATH="$_rep_mvwrap:$PATH" REPORT_MV_LOG="$ROOT/report-mv.log" REPORT_MV_RACE_DIR=0 \
    "$TEST_SHELL_BIN" -c '. "$1"; report_publish_force "$2" "$3"' \
    _ "$REPO_DIR/lib/report.sh" "$_rep_msrc" "$_rep_mdst" >/dev/null 2>&1 || _rep_mrc=$?
assert_eq "report_publish_force fails closed when -T/-h unavailable" "1" "$_rep_mrc"
if [ -f "$_rep_msrc" ] && [ ! -e "$_rep_mdst" ] && [ ! -L "$_rep_mdst" ]; then
    pass "report_publish_force fail-closed leaves source intact and destination absent"
else
    fail "report_publish_force fail-closed leaves source intact and destination absent"
fi
if grep -F -q 'UNSAFE ' "$ROOT/report-mv.log" 2>/dev/null; then
    fail "report_publish_force never invokes plain mv"
else
    pass "report_publish_force never invokes plain mv"
fi
_rep_mv_calls=$(wc -l < "$ROOT/report-mv.log" 2>/dev/null | tr -d ' ')
assert_eq "report_publish_force only tries -T then -h" "2" "$_rep_mv_calls"

# BSD fallback: a directory swapped mid-race must be rejected and the nested
# temporary file removed; no successful publication may be reported.
_rep_rsrc="$ROOT/report-mv-race-src"
_rep_rdst="$ROOT/report-mv-race-dst"
printf 'race-src\n' > "$_rep_rsrc"
rm -rf "$_rep_rdst" "$ROOT/report-mv-race.log"
_rep_rrc=0
PATH="$_rep_mvwrap:$PATH" REPORT_MV_LOG="$ROOT/report-mv-race.log" REPORT_MV_RACE_DIR=1 \
    "$TEST_SHELL_BIN" -c '. "$1"; report_publish_force "$2" "$3"' \
    _ "$REPO_DIR/lib/report.sh" "$_rep_rsrc" "$_rep_rdst" >/dev/null 2>&1 || _rep_rrc=$?
assert_eq "report_publish_force BSD fallback rejects mid-race directory" "1" "$_rep_rrc"
if [ -d "$_rep_rdst" ] && [ -z "$(ls -A "$_rep_rdst" 2>/dev/null)" ]; then
    pass "report_publish_force BSD fallback removes nested temp and publishes nothing"
else
    fail "report_publish_force BSD fallback removes nested temp and publishes nothing"
fi
if grep -F -q 'UNSAFE ' "$ROOT/report-mv-race.log" 2>/dev/null; then
    fail "BSD force fallback never invokes plain mv"
else
    pass "BSD force fallback never invokes plain mv"
fi

finish_tests
